part of 'app_state.dart';

// Push notifications for this device: registration with the server (Web Push, FCM, and iOS
// PushKit VoIP tokens), the mute map, and the tap that opens a chat. The server side and the rules
// are in docs/PUSH.md and the routes in docs/API.md. Nothing here reads a message.
//
// Flow: the settings switch calls enablePush (a tap, so the browser may ask for permission). After
// every sign-in the device registers again when it is on here, because sign-out removed its row.
// Mute changes and the show-sender switch re-send the device's row (debounced).

/// The server's answer to GET /api/v1/push/config.
class PushServerConfig {
  const PushServerConfig({
    this.webVapid,
    this.fcm = false,
    this.apns = false,
    this.apnsVoip = false,
  });

  /// The VAPID public key for browsers, or null when Web Push is off on this server.
  final String? webVapid;

  /// Native push through FCM is on on this server.
  final bool fcm;

  /// Direct iOS APNs push is on on this server.
  final bool apns;

  /// iOS PushKit VoIP call pushes through APNs are on on this server.
  final bool apnsVoip;

  factory PushServerConfig.fromJson(Map<String, dynamic> j) {
    final web = j['web'];
    final vapid = web is Map ? web['vapid_public'] : null;
    return PushServerConfig(
      webVapid: vapid is String && vapid.isNotEmpty ? vapid : null,
      fcm: j['fcm'] == true,
      apns: j['apns'] == true,
      apnsVoip: j['apns_voip'] == true,
    );
  }
}

/// What the settings row shows.
enum PushStatus { hidden, notSetUp, blocked, on, off }

/// The outcome of turning push on or off.
enum PushResult { on, off, blocked, declined, unavailable, failed }

/// The state behind the push functions below. One per [YapApp]. Tests replace [registrar].
class PushState {
  PushRegistrar registrar = createPushRegistrar();

  /// Loaded from the server at sign-in and when the settings page opens.
  PushServerConfig? config;
  bool configLoaded = false;

  /// Last known permission from the platform (refreshed by pushRefresh).
  PushPermission permission = PushPermission.prompt;

  /// A chat to open because a notification was tapped. The UI takes it (ui/push_open.dart).
  final ValueNotifier<String?> pendingOpen = ValueNotifier<String?>(null);

  bool _listening = false;
  StreamSubscription<String>? _openSub;
  StreamSubscription<PushRegistration>? _refreshSub;
  StreamSubscription<NativeVoipToken>? _voipSub;
  StreamSubscription<void>? _muteSub;
  Timer? _muteTimer;
  Timer? _subscriptionTimer;
  Timer? _expiryTimer;
  bool? _lastShowSender;
  String? _lastSyncedVoipKey;
  void Function()? _settingsListener;

  /// The longest a timer may wait: browsers cap a timer at about 24 days, so longer mutes are
  /// re-checked every few hours instead.
  static const _maxWait = Duration(hours: 6);

  void _cancelTimers() {
    _muteTimer?.cancel();
    _subscriptionTimer?.cancel();
    _expiryTimer?.cancel();
  }

  void dispose() {
    _cancelTimers();
    _openSub?.cancel();
    _refreshSub?.cancel();
    _voipSub?.cancel();
    _muteSub?.cancel();
    pendingOpen.dispose();
  }
}

extension PushActions on YapApp {
  /// The platform can take pushes here (desktop browser, or a configured phone app). The settings
  /// row is shown only then.
  bool get pushSupportedHere => push.registrar.supported;

  /// The platform can push and the server has it switched on for this platform.
  bool get pushAvailable {
    final c = push.config;
    if (c == null || !pushSupportedHere) return false;
    if (kIsWeb) return c.webVapid != null;
    final r = push.registrar;
    if (r is ApnsAwarePushRegistrar) {
      return r.acceptsServerConfig(fcm: c.fcm, apns: c.apns);
    }
    return c.fcm || c.apns;
  }

  /// Whether this device should register its iOS PushKit VoIP token with the server.
  /// Decoupled from [device.pushOnHere] so iOS CallKit incoming calls work out of the box unless
  /// the user explicitly opted out of notifications on this device.
  bool get _shouldRegisterVoip =>
      username != null &&
      !device.pushOptedOut &&
      (push.config?.apnsVoip ?? false) &&
      (device.pushOnHere || calls.nativeBridge.callKitEnabled);

  PushStatus get pushStatus {
    if (!pushSupportedHere) return PushStatus.hidden;
    if (!push.configLoaded) return PushStatus.off;
    if (!pushAvailable) return PushStatus.notSetUp;
    if (push.permission == PushPermission.denied) return PushStatus.blocked;
    return device.pushOnHere ? PushStatus.on : PushStatus.off;
  }

  /// Reads the platform permission again (the person may have changed it in the browser or OS).
  /// No network.
  Future<void> pushRefreshPermission() async {
    push.permission = await push.registrar.permission();
    _notifyStateChange(mlsChanged: false);
  }

  /// Loads the server config and the platform permission. Called at sign-in and by the settings page.
  Future<void> pushRefresh() async {
    push.permission = await push.registrar.permission();
    try {
      push.config = PushServerConfig.fromJson(await api.pushConfig());
    } on ApiException {
      push.config = null;
    }
    push.configLoaded = true;
    _notifyStateChange(mlsChanged: false);
  }

  /// The settings switch turned on. Must be called straight from the tap: the browser asks for
  /// permission only while the tap is fresh, so nothing awaits before the subscribe.
  Future<PushResult> enablePush() async {
    if (!pushAvailable) return PushResult.unavailable;
    final c = push.config!;
    final reg = await push.registrar.subscribe(
      PushConfig(vapidPublic: c.webVapid, fcm: c.fcm, apns: c.apns),
    );
    if (reg == null) {
      push.permission = await push.registrar.permission();
      _notifyStateChange(mlsChanged: false);
      if (push.permission == PushPermission.denied) return PushResult.blocked;
      // Permission was granted (for example on iOS) but APNs/FCM token is not ready yet:
      // report a transient failure rather than telling the user they declined permission.
      if (push.permission == PushPermission.granted) return PushResult.failed;
      return PushResult.declined;
    }
    push.permission = PushPermission.granted;
    if (!await _putRegistration(reg)) {
      _notifyStateChange(mlsChanged: false);
      return PushResult.failed;
    }
    await device.setPushOptedOut(false);
    await device.setPushPromptDismissed(true);
    await device.setPushOnHere(true);
    await updateSettings((s) => s.notifyDesktop = true);
    _startPushListeners();
    unawaited(_syncVoipToken(force: true));
    return PushResult.on;
  }

  /// The settings switch turned off: drop the platform subscription, then the server rows (push
  /// and iOS VoIP).
  Future<PushResult> disablePush() async {
    try {
      await push.registrar.unsubscribe();
    } catch (_) {
      // The platform could not confirm; the server removes a dead endpoint when a push fails.
    }
    try {
      await api.deletePushSubscription();
    } on ApiException {
      // Offline: see above.
    }
    try {
      await api.deleteVoipPush();
    } on ApiException {
      // Offline or VoIP not registered.
    }
    push._lastSyncedVoipKey = null;
    await device.setPushOptedOut(true);
    await device.setPushOnHere(false);
    await updateSettings((s) => s.notifyDesktop = false);
    push._cancelTimers();
    _notifyStateChange(mlsChanged: false);
    return PushResult.off;
  }

  /// Called when a session becomes active: start the listeners, then register this device again if
  /// it is on here (its row was removed at sign-out, or the browser may have a new subscription).
  Future<void> pushOnSignedIn() async {
    _startPushListeners();
    await pushRefresh();
    if (!kIsWeb &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        push.registrar is ApnsAwarePushRegistrar &&
        !device.pushOnHere &&
        !device.pushOptedOut &&
        pushAvailable &&
        push.permission == PushPermission.granted) {
      final result = await enablePush();
      if (result != PushResult.on) {
        await _syncVoipToken();
      }
    } else {
      await _resendRegistration();
      await _syncVoipToken();
    }
    syncPushActiveConversation(clearBadge: foreground);
  }

  /// Informs direct-APNs native code which chat is open in the foreground and clears the app
  /// badge on foreground resume.
  void syncPushActiveConversation({bool clearBadge = false}) {
    final r = push.registrar;
    if (r is! ApnsAwarePushRegistrar) return;
    unawaited(r.setActiveConversation(foreground ? openConversationId : null));
    if (clearBadge && foreground) {
      unawaited(r.clearBadge());
    }
  }

  /// Sign-out or revocation: drop the platform subscription, remove server push & VoIP rows, and
  /// clear this account's local opt-in flag so the device receives nothing for a signed-out user.
  Future<void> pushOnSignOut() async {
    push._cancelTimers();
    final hadVoip = push._lastSyncedVoipKey != null ||
        calls.nativeBridge.lastVoipToken != null ||
        calls.nativeBridge.callKitEnabled;
    push._lastSyncedVoipKey = null;
    final wasOn = device.pushOnHere;
    if (wasOn) {
      try {
        await push.registrar.unsubscribe();
      } catch (_) {}
      try {
        await api.deletePushSubscription();
      } on ApiException {
        // Offline or already revoked.
      }
    }
    if (wasOn || hadVoip) {
      try {
        await api.deleteVoipPush();
      } on ApiException {
        // Offline, unsupported, or already revoked.
      }
    }
    if (wasOn) {
      await device.setPushOnHere(false);
    }
  }

  Future<void> _resendRegistration() async {
    if (!device.pushOnHere || username == null || !pushAvailable) return;
    push.permission = await push.registrar.permission();
    if (push.permission != PushPermission.granted) {
      _notifyStateChange(mlsChanged: false);
      return;
    }
    final c = push.config!;
    final reg = await push.registrar.subscribe(
      PushConfig(vapidPublic: c.webVapid, fcm: c.fcm, apns: c.apns),
    );
    if (reg != null) await _putRegistration(reg);
    await _syncVoipToken();
  }

  Future<bool> _putRegistration(PushRegistration reg) async {
    try {
      await api.putPushSubscription(
        pushSubscriptionBody(reg, showSender: settings.notifyShowSender, muted: pushMuteMap()),
      );
      return true;
    } on ApiException {
      return false;
    }
  }

  /// Uploads the iOS PushKit VoIP token when VoIP registration is eligible and the server
  /// supports APNs VoIP pushes. Deduplicated by token/sandbox/user/showSender unless [force].
  Future<void> _syncVoipToken({NativeVoipToken? explicit, bool force = false}) async {
    final tok = explicit ?? calls.nativeBridge.lastVoipToken;
    if (tok == null || !_shouldRegisterVoip) return;
    final key = '$username|${tok.token}|${tok.sandbox}|${settings.notifyShowSender}';
    if (!force && push._lastSyncedVoipKey == key) return;
    try {
      await api.putVoipPush(
        token: tok.token,
        sandbox: tok.sandbox,
        showSender: settings.notifyShowSender,
        muted: pushMuteMap(),
      );
      push._lastSyncedVoipKey = key;
    } on ApiException {
      // Offline or server does not have APNs VoIP enabled.
    }
  }

  /// Listeners for mutes, token refresh, VoIP tokens, notification taps and the show-sender
  /// switch. Attached once per app.
  void _startPushListeners() {
    if (push._listening) return;
    push._listening = true;
    push._muteSub = pushMuteChanged.listen((_) => _schedulePushMuted());
    push._openSub = push.registrar.onOpenChat.listen((id) => push.pendingOpen.value = id);
    push._refreshSub = push.registrar.onRefresh.listen((reg) {
      if (device.pushOnHere && username != null) unawaited(_putRegistration(reg));
    });
    push._voipSub = calls.nativeBridge.onVoipToken.listen((tok) {
      if (username != null) unawaited(_syncVoipToken(explicit: tok));
    });
    push._lastShowSender = settings.notifyShowSender;
    push._settingsListener = _pushSettingsChanged;
    addListener(push._settingsListener!);
    _scheduleExpiry();
  }

  /// Sent whenever the show-sender switch changes, from this device or (through a sync) another one.
  void _pushSettingsChanged() {
    final now = settings.notifyShowSender;
    if (now == push._lastShowSender) return;
    push._lastShowSender = now;
    if (username == null) return;
    if (device.pushOnHere) {
      _scheduleSubscription();
    } else if (_shouldRegisterVoip) {
      unawaited(_syncVoipToken());
    }
  }

  void _scheduleSubscription() {
    push._subscriptionTimer?.cancel();
    push._subscriptionTimer = Timer(const Duration(milliseconds: 500), () => unawaited(_resendRegistration()));
  }

  /// Sends the mute map, 500 ms after the last change. Also re-arms the expiry timer.
  void _schedulePushMuted() {
    push._muteTimer?.cancel();
    push._muteTimer = Timer(const Duration(milliseconds: 500), () => unawaited(_sendPushMuted()));
    _scheduleExpiry();
  }

  Future<void> _sendPushMuted() async {
    if ((!device.pushOnHere && push._lastSyncedVoipKey == null) || username == null) return;
    try {
      await api.putPushMuted(pushMuteMap());
    } on ApiException {
      // Offline: the next mute change or sign-in sends it again.
    }
  }

  /// Wakes up when the next timed mute ends, so the server stops holding it.
  void _scheduleExpiry() {
    push._expiryTimer?.cancel();
    int? next;
    for (final until in pushMuteMap().values) {
      if (until >= 0 && (next == null || until < next)) next = until;
    }
    if (next == null) return;
    var wait = Duration(milliseconds: next - clock().millisecondsSinceEpoch + 50);
    if (wait < Duration.zero) {
      wait = Duration.zero;
    }
    if (wait > PushState._maxWait) {
      wait = PushState._maxWait;
    }
    push._expiryTimer = Timer(wait, _schedulePushMuted);
  }
}
