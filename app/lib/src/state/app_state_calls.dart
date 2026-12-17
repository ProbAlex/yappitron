// Calls: joining, leaving, the end-to-end key of each call (one per MLS epoch), and ringing.
// Part of [YapApp] (see app_state.dart). The media itself is behind [CallMedia].
//
// Ringing and the who-is-who of a call travel as ordinary encrypted control messages:
//   {ctl:'call', cd:{id, e:'start'}}   a call started in this chat (rings live recipients)
//   {ctl:'call', cd:{id, e:'end'}}     the starter ended it (clears the ring)
//   {ctl:'call', cd:{id, e:'hello', dev}}  a joiner's server device id (LiveKit knows only that)
// and a `sys` line when a call starts. Control messages are never shown, counted or archived.

part of 'app_state.dart';

/// A ring older than this is not shown (the caller's device may have gone away).
const _ringMaxAge = Duration(seconds: 60);

extension YapAppCalls on YapApp {
  // ------------------------------------------------------------------ availability

  /// Whether this server runs calls. False until `/calls/config` has answered.
  bool get callsEnabled => calls.enabled == true;

  /// The call this device is in, or null.
  CallSession? get activeCall => calls.session;

  /// Asks the server whether calls are on (once per session; a 404 means off).
  Future<void> loadCallsConfig() async {
    if (calls.enabled != null) return;
    try {
      final j = await api.callsConfig();
      calls.enabled = j['enabled'] == true;
      if (j['max_participants'] is int) calls.maxParticipants = j['max_participants'] as int;
    } on ApiException catch (e) {
      if (e.status == 404) calls.enabled = false;
      // Other errors (offline): stay unknown and ask again next time.
    }
    notifyListeners();
  }

  /// The name to show for [deviceId] in [callId]: this device's own username for itself, the
  /// username from its hello for others, or null when no hello has arrived yet (never the id).
  String? callNameFor(String callId, String deviceId) {
    if (deviceId == _deviceId) return username;
    return calls.namesByCall[callId]?[deviceId];
  }

  // ------------------------------------------------------------------- joining

  /// Starts a call in [c] and rings the other members (live ones only). Joins it at once.
  Future<void> startCall(Conversation c, {required bool video}) async {
    _checkCallable(c);
    final callId = newCallId();
    await joinCall(c, callId, video: video, startedByMe: true);
    final s = calls.session;
    if (s == null || s.callId != callId || !s.live) return;
    try {
      await _send(c, ctl: 'call', data: {'id': callId, 'e': 'start'});
      await _send(c, body: username == null ? callStartedLineUnknown : callStartedLine(username!), ctl: 'sys');
    } on ApiException {
      // The call is up even if the ring could not be sent.
    }
  }

  /// Joins the call [callId] of [c]. One call per device: a second join is refused.
  Future<void> joinCall(Conversation c, String callId, {required bool video, bool startedByMe = false}) async {
    _checkCallable(c);
    final cur = calls.session;
    if (cur != null) {
      if (cur.callId == callId) {
        calls.session!.screenOpen = true;
        notifyListeners();
        return;
      }
      throw ApiException(0, 'You are already in a call. Leave it first.');
    }
    final callIdBytes = decodeCallId(callId);
    if (callIdBytes == null) throw ApiException(0, 'This call link is damaged.');
    final gid = uuidBytes(c.id);
    final device = _device!;

    // The key for the current epoch, exported from the group. Fails for a removed member.
    final int epoch;
    final Uint8List key;
    try {
      if (!core.convIsActive(device, gid)) throw ApiException(403, 'You are no longer in this chat.');
      epoch = core.convEpoch(device, gid);
      key = deriveCallKey(core, device, gid, callIdBytes);
    } on CoreException {
      throw ApiException(403, 'You are no longer in this chat.');
    }

    final media = (calls.mediaFactory ?? () => LiveKitCallMedia())();
    final session = CallSession(
      conversationId: c.id,
      callId: callId,
      callIdBytes: callIdBytes,
      groupId: gid,
      startedByMe: startedByMe,
      media: media,
    );
    calls.session = session;
    session.mediaSub = media.changes.listen((_) => _onCallMediaChanged(session));
    notifyListeners();

    final String token;
    try {
      final t = await api.callToken(c.id, callId);
      token = t.token;
    } on ApiException catch (e) {
      calls.session = null;
      await _disposeMedia(session);
      if (e.status == 404) calls.enabled = false;
      notifyListeners();
      throw ApiException(e.status, e.status == 404 ? 'Calls are not available on this server.' : e.message);
    }
    try {
      await media.connect(
        url: _callUrl(),
        token: token,
        key: key,
        keyIndex: callKeyIndex(epoch),
      );
    } catch (e) {
      session
        ..state = CallState.failed
        ..failure = CallFailure.connect;
      calls.session = null;
      calls.failed = session;
      await _disposeMedia(session);
      notifyListeners();
      throw ApiException(0, 'Could not connect the call.', cause: e);
    }
    session
      ..installedEpoch = epoch
      ..sendEpoch = epoch
      ..state = CallState.connected;
    calls.namesByCall.putIfAbsent(callId, () => {});
    notifyListeners();

    // Devices in the call learn who is who from this message, which MLS authenticates.
    final hello = _deviceId;
    if (hello != null) {
      try {
        await _send(c, ctl: 'call', data: {'id': callId, 'e': 'hello', 'dev': hello});
      } on ApiException {
        // The names come later from the others' hellos; nothing else depends on this.
      }
    }

    // Starting state: microphone and camera as the settings say. The camera is on for a video call.
    try {
      await media.setMicrophone(settings.callsStartWithMic);
      session.mic = settings.callsStartWithMic;
    } catch (_) {
      session.notice = CallFailure.noMicrophone;
    }
    final camera = video || settings.callsStartWithCamera;
    if (camera) {
      try {
        await media.setCamera(true);
        session.camera = true;
      } catch (_) {
        // No camera (or permission): the call goes on without it.
      }
    }
    notifyListeners();
  }

  /// Calls are only for a chat this device can send in, with the other person's acceptance.
  void _checkCallable(Conversation c) {
    if (!callsEnabled) throw ApiException(0, 'Calls are not available on this server.');
    if (c.stale || c.state != ConversationState.joined) {
      throw ApiException(403, 'You can start a call once the chat is accepted.');
    }
    if (calls.session != null && calls.session!.conversationId != c.id) {
      throw ApiException(0, 'You are already in a call. Leave it first.');
    }
  }

  /// The LiveKit signalling URL: the app's own origin with a ws scheme. The server answers `url: "/"`
  /// and the gateway relays `/rtc` on this origin, so the web app's `connect-src 'self'` holds.
  Uri _callUrl() => api.base.replace(scheme: api.base.scheme == 'https' ? 'wss' : 'ws', path: '/', query: null);

  // ------------------------------------------------------------------- leaving

  /// Leaves the call. The starter also tells the chat the call is over.
  Future<void> leaveCall() async {
    final s = calls.session;
    if (s == null) return;
    calls.session = null;
    s.switchTimer?.cancel();
    calls.namesByCall.remove(s.callId);
    if (s.startedByMe) {
      final c = _convs[s.conversationId];
      if (c != null && !c.stale && c.state == ConversationState.joined) {
        try {
          await _send(c, ctl: 'call', data: {'id': s.callId, 'e': 'end'});
        } on ApiException {
          // Nothing else to do: the ring expires on its own.
        }
      }
    }
    await _disposeMedia(s);
    notifyListeners();
  }

  Future<void> _disposeMedia(CallSession s) async {
    await s.mediaSub?.cancel();
    s.mediaSub = null;
    await s.media.close();
  }

  /// The person has seen why a call failed.
  void dismissFailedCall() {
    if (calls.failed == null) return;
    calls.failed = null;
    notifyListeners();
  }

  /// The call screen is shown, or minimised to a bar while the call goes on.
  void setCallScreenOpen(bool open) {
    final s = calls.session;
    if (s == null || s.screenOpen == open) return;
    s.screenOpen = open;
    notifyListeners();
  }

  // ------------------------------------------------------------ media controls

  Future<void> toggleMic() async {
    final s = calls.session;
    if (s == null || !s.live) return;
    try {
      await s.media.setMicrophone(!s.mic);
      s.mic = !s.mic;
      s.notice = null;
    } catch (_) {
      s.notice = CallFailure.noMicrophone;
    }
    notifyListeners();
  }

  Future<void> toggleCamera() async {
    final s = calls.session;
    if (s == null || !s.live) return;
    try {
      await s.media.setCamera(!s.camera);
      s.camera = !s.camera;
    } catch (_) {
      s.notice = CallFailure.unknown;
    }
    notifyListeners();
  }

  /// [pickScreen] chooses between screens on desktop (the UI shows the list).
  Future<void> toggleScreenShare({Future<String?> Function(List<({String id, String name})> sources)? pickScreen}) async {
    final s = calls.session;
    if (s == null || !s.live) return;
    try {
      await s.media.setScreenShare(!s.screen, pickScreen: pickScreen);
      s.screen = !s.screen;
    } catch (_) {
      s.notice = CallFailure.unknown;
    }
    notifyListeners();
  }

  void _onCallMediaChanged(CallSession s) {
    if (calls.session != s) return;
    final status = s.media.status;
    if (status == CallMediaStatus.disconnected && s.live) {
      // Not left on purpose: the connection is gone for good.
      s.state = CallState.failed;
      s.failure = CallFailure.connect;
      calls.session = null;
      calls.failed = s;
      unawaited(_disposeMedia(s));
    }
    s.reconnecting = status == CallMediaStatus.reconnecting;
    notifyListeners();
  }

  // -------------------------------------------------------------- key rotation

  /// Called on every state change. When this device's MLS epoch moved on (someone joined, left or
  /// was removed) while a call is open, derive the new call key and rotate: see [_rotateCallKey].
  void callsOnStateChanged() {
    final s = calls.session;
    final d = _device;
    if (s == null || d == null || s.state != CallState.connected) return;
    final int epoch;
    try {
      if (!core.convIsActive(d, s.groupId)) {
        _callRemoved(s);
        return;
      }
      epoch = core.convEpoch(d, s.groupId);
    } on CoreException {
      _callRemoved(s);
      return;
    }
    if (epoch == s.installedEpoch) return;
    s.installedEpoch = epoch; // claimed now, so repeated notifications do not queue twice
    calls.keyQueue = calls.keyQueue.then((_) => _rotateCallKey(s, epoch)).catchError((Object e, StackTrace st) {
      onBackgroundError?.call(e, st);
    });
  }

  /// The order that matters: this device first installs the new key where every receiver will
  /// look for it, and only after the grace period starts encrypting with it. Frames sent during
  /// the grace period still use the old key, which stays installed.
  Future<void> _rotateCallKey(CallSession s, int epoch) async {
    if (calls.session != s) return;
    final Uint8List key;
    try {
      key = deriveCallKey(core, _device!, s.groupId, s.callIdBytes);
    } on CoreException {
      _callRemoved(s);
      return;
    }
    await s.media.installKey(key, callKeyIndex(epoch));
    s.switchTimer?.cancel();
    s.switchTimer = Timer(calls.keySwitchGrace, () {
      // Only the newest epoch is switched to; a later one has its own timer.
      if (calls.session != s || s.installedEpoch != epoch) return;
      unawaited(s.media.useKeyIndex(callKeyIndex(epoch)).then((_) => s.sendEpoch = epoch));
    });
  }

  /// This device is no longer in the chat's group: it cannot follow the call's keys any more.
  void _callRemoved(CallSession s) {
    if (calls.session != s) return;
    s.state = CallState.failed;
    s.failure = CallFailure.removed;
    calls.session = null;
    calls.failed = s;
    s.switchTimer?.cancel();
    unawaited(_disposeMedia(s));
    notifyListeners();
  }

  // ------------------------------------------------------------------ ringing

  /// Handles a call control message of [c] (called for live messages and for history alike).
  /// [live]: it arrived while this device is connected, not while it catches up on history.
  void callsOnControl(Conversation c, ChatMessage m, {required bool live}) {
    final d = m.data ?? const <String, dynamic>{};
    final callId = decodeCallId(d['id']) == null ? null : d['id'] as String;
    if (callId == null) return;
    switch (d['e']) {
      case 'start':
        _onRingStart(c, m, callId, live: live);
      case 'end':
        final ring = c.incomingCall;
        if (ring != null && ring.callId == callId && (m.mine || m.sender == ring.from)) {
          c.incomingCall = null;
          notifyListeners();
        }
      case 'hello':
        final dev = d['dev'];
        if (dev is String && dev.isNotEmpty && dev.length <= 64 && m.sender.isNotEmpty) {
          (calls.namesByCall[callId] ??= {})[dev] = m.sender;
          notifyListeners();
        }
    }
  }

  void _onRingStart(Conversation c, ChatMessage m, String callId, {required bool live}) {
    if (!live || m.mine || calls.session != null) return;
    if (c.chat.muted || c.stale || c.state != ConversationState.joined) return;
    final age = DateTime.now().difference(m.time);
    if (age >= _ringMaxAge || age < const Duration(seconds: -10)) return;
    c.incomingCall = IncomingCall(callId: callId, from: m.sender, at: m.time);
    calls.ringTimers[c.id]?.cancel();
    calls.ringTimers[c.id] = Timer(_ringMaxAge - age, () {
      if (c.incomingCall?.callId == callId) {
        c.incomingCall = null;
        notifyListeners();
      }
    });
    notifyListeners();
  }

  /// Ignoring a ring only dismisses it on this device.
  void dismissIncomingCall(Conversation c) {
    calls.ringTimers[c.id]?.cancel();
    c.incomingCall = null;
    notifyListeners();
  }
}
