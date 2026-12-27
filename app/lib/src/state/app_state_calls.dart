// Calls: joining, leaving, the end-to-end key of each call (one per MLS epoch), ringing,
// foreground ringtone, speakerphone/camera controls, and native iOS CallKit / Android CallService
// coordination. Part of [YapApp] (see app_state.dart). The media itself is behind [CallMedia].
//
// Ringing and the who-is-who of a call travel as ordinary encrypted control messages:
//   {ctl:'call', cd:{id, e:'start'}}       a call started in this chat (rings live recipients)
//   {ctl:'call', cd:{id, e:'end'}}         the last participant ended it (clears the ring)
//   {ctl:'call', cd:{id, e:'leave', dev}}  one device left while others stay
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

  /// The active call known for [conversationId], or null.
  OngoingCall? ongoingCallFor(String conversationId) => calls.ongoingByChat[conversationId];

  // ------------------------------------------------------------------ native call bridge

  /// Initializes the native CallKit/PushKit (iOS) and CallStyle/Telecom (Android) bridge once.
  /// Safe no-op on web, desktop, and unit tests.
  Future<void> initNativeCalls() async {
    if (calls.nativeListening) return;
    calls.nativeListening = true;
    final bridge = calls.nativeBridge;
    calls.nativeSubs
      ..add(bridge.onIncomingCall.listen(_onNativeIncomingCall))
      ..add(bridge.onAnswerCall.listen((e) {
        unawaited(
          acceptNativeIncomingCall(
            convId: e.convId,
            callId: e.callId,
            video: e.video,
            uuid: e.uuid,
          ).catchError((Object err, StackTrace st) {
            onBackgroundError?.call(err, st);
          }),
        );
      }))
      ..add(bridge.onEndCall.listen(_onNativeEndCall))
      ..add(bridge.onMuteChanged.listen(_onNativeMuteChanged))
      ..add(bridge.onAudioSessionActivated.listen((_) {
        calls.nativeAudioActivated = true;
        if (calls.callKitModeActive) {
          unawaited(LiveKitCallMedia.setExternalAudioActive(true));
        }
        final s = calls.session;
        if (s != null &&
            s.state == CallState.connected &&
            settings.callsStartWithMic &&
            !s.mic &&
            !s.userMutedMic) {
          unawaited(_setMic(s, want: true, notifyNative: true));
        }
      }))
      ..add(bridge.onAudioSessionDeactivated.listen((_) {
        calls.nativeAudioActivated = false;
        if (calls.callKitModeActive) {
          unawaited(LiveKitCallMedia.setExternalAudioActive(false));
        }
      }));
    final launch = await bridge.init();
    if (_disposed) return;
    calls.nativeAudioActivated = bridge.audioSessionActivated;
    if (calls.callKitModeActive && calls.nativeAudioActivated) {
      unawaited(LiveKitCallMedia.setExternalAudioActive(true));
    }
    if (launch == null) return;
    if (phase == Phase.signedIn) {
      unawaited(
        _handleNativeLaunchCall(launch).catchError((Object err, StackTrace st) {
          onBackgroundError?.call(err, st);
        }),
      );
    } else {
      calls.pendingNativeCall = launch;
    }
  }

  Future<void> _consumePendingNativeCall() async {
    final launch = calls.pendingNativeCall;
    if (launch == null || phase != Phase.signedIn) return;
    calls.pendingNativeCall = null;
    await _handleNativeLaunchCall(launch);
  }

  Future<void> _handleNativeLaunchCall(NativeLaunchCall launch) async {
    if (launch.action == 'answer') {
      await acceptNativeIncomingCall(
        convId: launch.convId,
        callId: launch.callId,
        video: launch.video,
        uuid: launch.uuid,
      );
    } else {
      _onNativeIncomingCall(
        NativeIncomingCallEvent(
          uuid: launch.uuid,
          convId: launch.convId,
          callId: launch.callId,
          caller: launch.caller,
          video: launch.video,
        ),
      );
    }
  }

  void _onNativeIncomingCall(NativeIncomingCallEvent e) {
    if (_disposed) return;
    if (phase != Phase.signedIn) {
      calls.pendingNativeCall = NativeLaunchCall(
        uuid: e.uuid,
        convId: e.convId,
        callId: e.callId,
        caller: e.caller,
        video: e.video,
        action: 'incoming',
      );
      return;
    }
    final c = _convs[e.convId];
    final blocked = isBlocked(e.caller) || (c != null && isBlocked(c.peer));
    if (c == null || calls.session != null || isMuted(c.id) || blocked) {
      if (e.uuid.isNotEmpty) {
        unawaited(calls.nativeBridge.dismissIncomingCall(uuid: e.uuid));
      }
      return;
    }
    _markOngoing(c.id, e.callId, startedBy: e.caller.isNotEmpty ? e.caller : null);
    c.incomingCall = IncomingCall(
      callId: e.callId,
      from: e.caller.isNotEmpty ? e.caller : c.title,
      at: _now(),
      video: e.video,
      nativeUuid: e.uuid,
    );
    calls.ringTimers[c.id]?.cancel();
    calls.ringTimers[c.id] = Timer(_ringMaxAge, () {
      if (c.incomingCall?.callId == e.callId) {
        c.incomingCall = null;
        _syncRingtoneState();
        _notifyCallOnly();
      }
    });
    _syncRingtoneState();
    _notifyCallOnly();
  }

  void _onNativeEndCall(NativeEndCallEvent e) {
    if (_disposed) return;
    final s = calls.session;
    if (s != null && (s.nativeUuid == e.uuid || (e.callId.isNotEmpty && s.callId == e.callId))) {
      unawaited(leaveCall(fromNative: true));
      return;
    }
    for (final c in _convs.values) {
      final inc = c.incomingCall;
      if (inc != null && (inc.nativeUuid == e.uuid || (e.callId.isNotEmpty && inc.callId == e.callId))) {
        dismissIncomingCall(c, fromNative: true);
      }
    }
  }

  void _onNativeMuteChanged(NativeMuteChangedEvent e) {
    if (_disposed) return;
    final s = calls.session;
    if (s == null || !s.live) return;
    if (s.nativeUuid != null && s.nativeUuid != e.uuid) return;
    final wantMic = !e.muted;
    if (s.mic == wantMic) return;
    unawaited(_setMic(s, want: wantMic, notifyNative: false, userInitiated: true));
  }

  /// Joins a call directly from an iOS CallKit or Android incoming-call Accept action.
  Future<void> acceptNativeIncomingCall({
    required String convId,
    required String callId,
    required bool video,
    String? uuid,
  }) async {
    if (_disposed) return;
    if (phase != Phase.signedIn) {
      calls.pendingNativeCall = NativeLaunchCall(
        uuid: uuid ?? callId,
        convId: convId,
        callId: callId,
        caller: '',
        video: video,
        action: 'answer',
      );
      return;
    }
    _rt?.resume();
    if (calls.enabled == null) {
      await loadCallsConfig(force: true);
    }
    await _enqueue(_refresh);
    final c = _convs[convId];
    if (c == null || !callsEnabled || c.stale || c.state != ConversationState.joined) {
      if (uuid != null && uuid.isNotEmpty) {
        unawaited(calls.nativeBridge.reportCallEnded(uuid: uuid, reason: 'failed'));
      }
      return;
    }
    dismissIncomingCall(c, fromNative: true);
    try {
      await joinCall(c, callId, video: video, nativeUuid: uuid);
    } catch (_) {
      if (uuid != null && uuid.isNotEmpty) {
        unawaited(calls.nativeBridge.reportCallEnded(uuid: uuid, reason: 'failed'));
      }
      rethrow;
    }
  }

  /// Asks the server whether calls are on (once per session; a 404 means off). After an offline
  /// failure it can be retried with exponential backoff; [force] skips the backoff wait.
  Future<void> loadCallsConfig({bool force = false}) async {
    if (calls.enabled != null || calls.loadingCallsConfig) return;
    final now = _now();
    final last = calls.callsConfigAttemptedAt;
    if (!force && last != null) {
      if (now.isBefore(last)) return;
      if (calls.callsConfigFailures > 0) {
        final shift = (calls.callsConfigFailures - 1).clamp(0, 20);
        var backoff = calls.callsConfigRetryBase * (1 << shift);
        if (backoff > calls.callsConfigRetryMax) backoff = calls.callsConfigRetryMax;
        if (now.difference(last) < backoff) return;
      }
    }
    calls.loadingCallsConfig = true;
    calls.callsConfigAttemptedAt = now;
    var changed = false;
    try {
      final j = await api.callsConfig();
      if (_disposed) return;
      calls.enabled = j['enabled'] == true;
      if (j['max_participants'] is int) calls.maxParticipants = j['max_participants'] as int;
      calls.callsConfigFailures = 0;
      changed = true;
    } on ApiException catch (e) {
      if (_disposed) return;
      if (e.status == 404) {
        calls.enabled = false;
        changed = true;
      } else {
        calls.callsConfigFailures++;
      }
    } catch (_) {
      if (!_disposed) calls.callsConfigFailures++;
    } finally {
      calls.loadingCallsConfig = false;
    }
    if (changed && !_disposed) _notifyCallOnly();
  }

  /// Asks the server for the active call in [conversationId] and updates [calls.ongoingByChat].
  /// The lookup is cached for a few seconds unless [force]. A failed lookup marks the chat in
  /// [calls.activeCallLookupFailed] (except transient 429 rate limits) and never clears a known call.
  Future<void> refreshActiveCall(
    String conversationId, {
    bool force = false,
    bool ignoreGrace = false,
  }) async {
    if (!callsEnabled) return;
    final now = _now();
    final checked = calls.activeCallCheckedAt[conversationId];
    if (!force &&
        checked != null &&
        !now.isBefore(checked) &&
        now.difference(checked) < calls.activeCallRefresh) {
      return;
    }
    calls.activeCallCheckedAt[conversationId] = now;
    final generation = (calls.activeCallLookupGeneration[conversationId] ?? 0) + 1;
    calls.activeCallLookupGeneration[conversationId] = generation;
    bool current() =>
        !_disposed &&
        calls.activeCallLookupGeneration[conversationId] == generation;
    try {
      final activeId = await api.callActive(conversationId);
      if (!current() || !callsEnabled) return;
      final hadFailure = calls.activeCallLookupFailed.remove(conversationId);
      final prev = calls.ongoingByChat[conversationId];
      var changed = hadFailure;
      if (activeId == null) {
        final grace = calls.ongoingGraceUntil[conversationId];
        final inGrace = !ignoreGrace && grace != null && _now().isBefore(grace);
        if (prev != null && !inGrace) {
          calls.ongoingByChat.remove(conversationId);
          calls.ongoingGraceUntil.remove(conversationId);
          changed = true;
        }
      } else if (prev?.callId != activeId) {
        calls.ongoingGraceUntil.remove(conversationId);
        calls.ongoingByChat[conversationId] = OngoingCall(callId: activeId, updatedAt: _now());
        changed = true;
      } else {
        calls.ongoingGraceUntil.remove(conversationId);
        prev!.updatedAt = _now();
      }
      if (changed) _notifyCallOnly();
    } on ApiException catch (e) {
      if (!current()) return;
      if (e.status == 404) {
        calls.enabled = false;
        calls.activeCallLookupFailed.add(conversationId);
        _notifyCallOnly();
        return;
      }
      // Do not treat background rate limiting (429) as a hard blocker when starting/joining a call.
      if (e.status == 429) return;
      if (!callsEnabled) return;
      final added = calls.activeCallLookupFailed.add(conversationId);
      if (added) _notifyCallOnly();
    }
  }

  /// The name to show for [deviceId] in [callId]: this device's own username for itself, the
  /// username from its hello for others, or null when no hello has arrived yet (never the id).
  String? callNameFor(String callId, String deviceId) {
    if (deviceId == _deviceId) return username;
    return calls.namesByCall[callId]?[deviceId];
  }

  // ------------------------------------------------------------------- joining

  /// Starts a call in [c] and rings the other members (live ones only). Joins it at once.
  /// If the chat already has a call going on, joins that call instead of starting a second room.
  Future<void> startCall(Conversation c, {required bool video}) async {
    _checkCallable(c);
    // Always ask the server: a cached ongoing call may be stale or a different room may be live.
    await refreshActiveCall(c.id, force: true, ignoreGrace: true);
    if (!callsEnabled) throw ApiException(0, CallText.errDisabled);
    if (calls.activeCallLookupFailed.contains(c.id)) {
      throw ApiException(0, CallText.errCheckCall);
    }
    final active = ongoingCallFor(c.id);
    if (active != null) {
      await joinCall(c, active.callId, video: video);
      return;
    }
    final callId = newCallId();
    await joinCall(c, callId, video: video, startedByMe: true);
    final s = calls.session;
    if (s == null || s.callId != callId || !s.live) return;
    try {
      await _send(c, ctl: 'call', data: {'id': callId, 'e': 'start', if (video) 'v': true});
      await _send(c, body: username == null ? callStartedLineUnknown : callStartedLine(username!), ctl: 'sys');
    } on ApiException {
      // The call is up even if the ring could not be sent.
    }
  }

  bool _joinAbandoned(CallSession session) => _disposed || !identical(calls.session, session);

  /// Joins the call [callId] of [c]. One call per device: a second join is refused.
  Future<void> joinCall(
    Conversation c,
    String callId, {
    required bool video,
    bool startedByMe = false,
    String? nativeUuid,
    bool answeredNativeIncoming = false,
    String? nativeCaller,
  }) async {
    final matchingRing = c.incomingCall?.callId == callId ? c.incomingCall : null;
    final inheritedNativeUuid = nativeUuid ?? matchingRing?.nativeUuid;
    final notifyNativeAnswered =
        answeredNativeIncoming || (nativeUuid == null && matchingRing?.nativeUuid != null);
    final effectiveCaller = (nativeCaller != null && nativeCaller.isNotEmpty)
        ? nativeCaller
        : (matchingRing != null && matchingRing.from.isNotEmpty ? matchingRing.from : c.title);

    void failUnstartedNativeCall() {
      if (notifyNativeAnswered && inheritedNativeUuid != null && calls.nativeBridge.isSupported) {
        unawaited(calls.nativeBridge.reportCallEnded(uuid: inheritedNativeUuid, reason: 'failed'));
      }
    }

    try {
      _checkCallable(c);
    } catch (_) {
      failUnstartedNativeCall();
      rethrow;
    }
    final cur = calls.session;
    if (cur != null) {
      if (cur.callId == callId) {
        calls.session!.screenOpen = true;
        _notifyCallOnly();
        return;
      }
      failUnstartedNativeCall();
      throw ApiException(0, CallText.errAlreadyIn);
    }
    final callIdBytes = decodeCallId(callId);
    if (callIdBytes == null) {
      failUnstartedNativeCall();
      throw ApiException(0, CallText.errBrokenLink);
    }
    final gid = uuidBytes(c.id);
    final device = _device!;

    // The key for the current epoch, exported from the group. Fails for a removed member.
    final int epoch;
    final Uint8List key;
    try {
      if (!core.convIsActive(device, gid)) throw ApiException(403, CallText.errRemoved);
      epoch = core.convEpoch(device, gid);
      key = deriveCallKey(core, device, gid, callIdBytes);
    } on CoreException {
      failUnstartedNativeCall();
      throw ApiException(403, CallText.errRemoved);
    } catch (_) {
      failUnstartedNativeCall();
      rethrow;
    }

    // Clear any in-app ring and stop ringtone immediately once joining.
    if (c.incomingCall != null) {
      calls.ringTimers[c.id]?.cancel();
      c.incomingCall = null;
      _syncRingtoneState();
    }

    final useNativeCallSystem = calls.nativeBridge.isSupported && calls.mediaFactory == null;
    final reportOutgoing = useNativeCallSystem && startedByMe && inheritedNativeUuid == null;
    final effectiveNativeUuid = inheritedNativeUuid ?? (reportOutgoing ? newUuid() : null);

    final media = (calls.mediaFactory ?? () => LiveKitCallMedia())();
    final session = CallSession(
      conversationId: c.id,
      callId: callId,
      callIdBytes: callIdBytes,
      groupId: gid,
      startedByMe: startedByMe,
      media: media,
      video: video,
      speakerphone: video,
      nativeUuid: effectiveNativeUuid,
    );
    calls.session = session;
    session.mediaSub = media.changes.listen((_) => _onCallMediaChanged(session));
    _syncRingtoneState();
    _notifyCallOnly();

    await _messageSounds.stopRingtone();
    if (_joinAbandoned(session)) {
      await _disposeMedia(session);
      return;
    }

    final hasCallKitCall =
        useNativeCallSystem &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        calls.nativeBridge.callKitEnabled &&
        (startedByMe || inheritedNativeUuid != null);
    if (hasCallKitCall) {
      calls.callKitModeActive = true;
      await LiveKitCallMedia.prepareForCallKit(alreadyActivated: calls.nativeAudioActivated);
      if (_joinAbandoned(session)) {
        _endNativeCallIfNeeded(session, reason: 'localEnded', fromNative: true);
        await _disposeMedia(session);
        return;
      }
    } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      calls.callKitModeActive = false;
      await LiveKitCallMedia.releaseCallKitAudio();
      if (_joinAbandoned(session)) {
        await _disposeMedia(session);
        return;
      }
    }

    if (effectiveNativeUuid != null) {
      if (reportOutgoing) {
        unawaited(
          calls.nativeBridge.reportOutgoingCall(
            uuid: effectiveNativeUuid,
            convId: c.id,
            callId: callId,
            handle: c.title,
            video: video,
          ),
        );
      } else if (notifyNativeAnswered && calls.nativeBridge.isSupported) {
        unawaited(
          calls.nativeBridge.reportIncomingCallAnswered(
            uuid: effectiveNativeUuid,
            convId: c.id,
            callId: callId,
            caller: effectiveCaller,
            video: video,
          ),
        );
      }
    }

    final String token;
    try {
      final t = await api.callToken(c.id, callId, video: video);
      token = t.token;
    } catch (e) {
      final owner = identical(calls.session, session) && !_disposed;
      if (owner) calls.session = null;
      _endNativeCallIfNeeded(session, reason: 'failed');
      await _disposeMedia(session);
      if (!owner) return;
      if (e is ApiException && e.status == 404) calls.enabled = false;
      _notifyCallOnly();
      if (e is ApiException) {
        throw ApiException(e.status, e.status == 404 ? CallText.errDisabled : e.message, cause: e.cause);
      }
      throw ApiException(0, CallText.errConnect, cause: e);
    }
    if (_joinAbandoned(session)) {
      if (startedByMe) {
        unawaited(api.cancelCall(c.id, callId).catchError((Object _) {}));
      }
      await _disposeMedia(session);
      return;
    }

    try {
      await media.connect(
        url: _callUrl(),
        token: token,
        key: key,
        keyIndex: callKeyIndex(epoch),
        initialSpeaker: session.speakerphone,
      );
    } catch (e) {
      final owner = identical(calls.session, session) && !_disposed;
      if (owner) {
        session
          ..state = CallState.failed
          ..failure = CallFailure.connect;
        calls.session = null;
        calls.failed = session;
      }
      if (startedByMe) {
        unawaited(api.cancelCall(c.id, callId).catchError((Object _) {}));
      }
      _endNativeCallIfNeeded(session, reason: 'failed');
      await _disposeMedia(session);
      if (!owner) return;
      _notifyCallOnly();
      throw ApiException(0, CallText.errConnect, cause: e);
    }
    if (_joinAbandoned(session)) {
      if (startedByMe) {
        unawaited(api.cancelCall(c.id, callId).catchError((Object _) {}));
      }
      await _disposeMedia(session);
      return;
    }

    session
      ..installedEpoch = epoch
      ..sendEpoch = epoch
      ..state = CallState.connected;
    if (session.media.peers.any((p) => !p.isLocal)) {
      session.everHadRemotePeer = true;
    }
    calls.namesByCall.putIfAbsent(callId, () => {});
    calls.ongoingByChat[c.id] = OngoingCall(callId: callId, updatedAt: _now());
    calls.activeCallLookupFailed.remove(c.id);
    if (session.nativeUuid != null && calls.nativeBridge.isSupported) {
      unawaited(calls.nativeBridge.reportCallConnected(uuid: session.nativeUuid!));
    }
    _notifyCallOnly();

    // Devices in the call learn who is who from this message, which MLS authenticates.
    final hello = _deviceId;
    if (hello != null) {
      try {
        await _send(c, ctl: 'call', data: {'id': callId, 'e': 'hello', 'dev': hello});
      } catch (_) {
        // The names come later from the others' hellos; nothing else depends on this.
      }
      if (_joinAbandoned(session)) {
        await _disposeMedia(session);
        return;
      }
    }

    // Starting state: microphone and camera as the settings say. The camera is on for a video call.
    var micOn = false;
    try {
      await media.setMicrophone(settings.callsStartWithMic);
      micOn = true;
    } catch (_) {}
    if (_joinAbandoned(session)) {
      await _disposeMedia(session);
      return;
    }
    if (micOn) {
      session.mic = settings.callsStartWithMic;
    } else {
      session.notice = CallFailure.noMicrophone;
    }
    final camera = video || settings.callsStartWithCamera;
    if (camera) {
      var cameraOn = false;
      try {
        await media.setCamera(true);
        cameraOn = true;
      } catch (_) {
        // No camera (or permission): the call goes on without it.
      }
      if (_joinAbandoned(session)) {
        await _disposeMedia(session);
        return;
      }
      if (cameraOn) session.camera = true;
    }
    if (_joinAbandoned(session)) return;
    _notifyCallOnly();
  }

  void _endNativeCallIfNeeded(CallSession s, {required String reason, bool fromNative = false}) {
    if (!fromNative && s.nativeUuid != null && calls.nativeBridge.isSupported) {
      unawaited(calls.nativeBridge.reportCallEnded(uuid: s.nativeUuid!, reason: reason));
    }
    if (calls.callKitModeActive) {
      calls.callKitModeActive = false;
      calls.nativeAudioActivated = false;
      unawaited(LiveKitCallMedia.releaseCallKitAudio());
    }
  }

  /// Calls are only for a chat this device can send in, with the other person's acceptance.
  void _checkCallable(Conversation c) {
    if (!callsEnabled) throw ApiException(0, CallText.errDisabled);
    if (c.stale || c.state != ConversationState.joined) {
      throw ApiException(403, CallText.errNotAccepted);
    }
    if (calls.session != null && calls.session!.conversationId != c.id) {
      throw ApiException(0, CallText.errAlreadyIn);
    }
  }

  /// The LiveKit signalling URL: the app's own origin with a ws scheme. The server answers `url: "/"`
  /// and the gateway relays `/rtc` on this origin, so the web app's `connect-src 'self'` holds.
  Uri _callUrl() => api.base.replace(scheme: api.base.scheme == 'https' ? 'wss' : 'ws', path: '/', query: null);

  // ------------------------------------------------------------------- leaving

  /// Leaves the call. The last person left also tells the chat the call is over; if someone
  /// remains, this device only announces that it left and keeps the call discoverable.
  Future<void> leaveCall({bool fromNative = false}) async {
    final s = calls.session;
    if (s == null) return;
    final wasConnected = s.state == CallState.connected;
    final othersRemain = s.media.peers.any((p) => !p.isLocal);
    final neverAnswered = s.startedByMe && !othersRemain && !s.everHadRemotePeer;
    calls.session = null;
    s.switchTimer?.cancel();
    _endNativeCallIfNeeded(s, reason: 'localEnded', fromNative: fromNative);
    if (othersRemain) {
      final ongoing = calls.ongoingByChat[s.conversationId];
      if (ongoing != null && ongoing.callId == s.callId) {
        ongoing.updatedAt = _now();
      } else {
        calls.ongoingByChat[s.conversationId] = OngoingCall(callId: s.callId, updatedAt: _now());
      }
      calls.ongoingGraceUntil[s.conversationId] = _now().add(const Duration(seconds: 8));
    } else {
      calls.namesByCall.remove(s.callId);
      calls.ongoingGraceUntil.remove(s.conversationId);
      if (calls.ongoingByChat[s.conversationId]?.callId == s.callId) {
        calls.ongoingByChat.remove(s.conversationId);
      }
    }
    // Close the call UI at once; the control message, cancel push, and media teardown follow.
    _notifyCallOnly();
    final c = _convs[s.conversationId];
    if (neverAnswered) {
      // Dismiss offline push / CallKit / service-worker notifications when hanging up before anyone joined.
      unawaited(api.cancelCall(s.conversationId, s.callId).catchError((Object _) {}));
    }
    try {
      // Only send `{ctl:'call', e:'end'}` or `'leave'` when we actually reached the connected
      // state — never broadcast `'end'` when cancelling a join attempt while still connecting!
      if (wasConnected && c != null && !c.stale && c.state == ConversationState.joined) {
        await _send(
          c,
          ctl: 'call',
          data: {
            'id': s.callId,
            'e': othersRemain ? 'leave' : 'end',
            if (othersRemain && _deviceId != null) 'dev': _deviceId,
          },
        );
      }
    } catch (_) {
      // Nothing else to do: the ring expires on its own and the server still knows the room.
    } finally {
      await _disposeMedia(s);
    }
    await refreshActiveCall(s.conversationId, force: true);
    // If the app was backgrounded while the call was active on mobile, suspend WebSocket now.
    if (!foreground && _isMobilePlatform && calls.session == null) {
      _rt?.suspend();
    }
  }

  Future<void> _disposeMedia(CallSession s) async {
    if (s.mediaClosed) return;
    s.mediaClosed = true;
    try {
      await s.mediaSub?.cancel();
    } catch (_) {}
    s.mediaSub = null;
    try {
      await s.media.close();
    } catch (_) {}
  }

  /// The person has seen why a call failed.
  void dismissFailedCall() {
    if (calls.failed == null) return;
    calls.failed = null;
    _notifyCallOnly();
  }

  /// The call screen is shown, or minimised to a bar while the call goes on.
  void setCallScreenOpen(bool open) {
    final s = calls.session;
    if (s == null || s.screenOpen == open) return;
    s.screenOpen = open;
    _notifyCallOnly();
  }

  // ------------------------------------------------------------ media controls

  Future<void> toggleMic() async {
    final s = calls.session;
    if (s == null || !s.live) return;
    await _setMic(s, notifyNative: true, userInitiated: true);
  }

  Future<void> _setMic(
    CallSession s, {
    bool? want,
    required bool notifyNative,
    bool userInitiated = false,
  }) async {
    final done = Completer<void>();
    s.micQueue = s.micQueue.then((_) async {
      try {
        if (calls.session != s || !s.live) return;
        final target = want ?? !s.mic;
        try {
          await s.media.setMicrophone(target);
          if (calls.session != s) return;
          s.mic = target;
          if (userInitiated) s.userMutedMic = !target;
          s.notice = null;
          if (notifyNative && s.nativeUuid != null && calls.nativeBridge.isSupported) {
            unawaited(calls.nativeBridge.setMuted(uuid: s.nativeUuid!, muted: !target));
          }
        } catch (_) {
          if (calls.session == s) s.notice = CallFailure.noMicrophone;
        }
        if (calls.session == s) _notifyCallOnly();
      } finally {
        done.complete();
      }
    });
    await done.future;
  }

  Future<void> toggleCamera() async {
    final s = calls.session;
    if (s == null || !s.live) return;
    await _setCamera(s, userInitiated: true);
  }

  Future<void> _setCamera(
    CallSession s, {
    bool? want,
    bool userInitiated = false,
  }) async {
    final done = Completer<void>();
    s.cameraQueue = s.cameraQueue.then((_) async {
      try {
        if (calls.session != s || !s.live) return;
        final target = want ?? !s.camera;
        try {
          await s.media.setCamera(target);
          if (calls.session != s) return;
          s.camera = target;
          if (userInitiated) s.userDisabledCamera = !target;
          s.notice = null;
        } catch (_) {
          if (userInitiated && calls.session == s) s.notice = CallFailure.unknown;
        }
        if (calls.session == s) _notifyCallOnly();
      } finally {
        done.complete();
      }
    });
    await done.future;
  }

  /// Retries enabling mic and camera when returning to the foreground (for calls answered from
  /// the Lock Screen where iOS temporarily blocked audio/camera capture).
  void _retryCallMediaOnForeground() {
    final s = calls.session;
    if (s == null || s.state != CallState.connected) return;
    if (settings.callsStartWithMic && !s.mic && !s.userMutedMic) {
      unawaited(_setMic(s, want: true, notifyNative: true));
    }
    if ((s.video || settings.callsStartWithCamera) && !s.camera && !s.userDisabledCamera) {
      unawaited(_setCamera(s, want: true));
    }
  }

  /// Toggles loudspeaker vs earpiece audio output during an active call (mobile).
  Future<void> toggleSpeakerphone() async {
    final s = calls.session;
    if (s == null || !s.live) return;
    final done = Completer<void>();
    s.speakerQueue = s.speakerQueue.then((_) async {
      try {
        if (calls.session != s || !s.live) return;
        final want = !s.speakerphone;
        try {
          await s.media.setSpeakerphoneOn(want);
          if (calls.session != s) return;
          s.speakerphone = want;
        } catch (_) {
          // Audio route unavailable on this platform.
        }
        if (calls.session == s) _notifyCallOnly();
      } finally {
        done.complete();
      }
    });
    await done.future;
  }

  /// Flips between front and back cameras while the camera is active (mobile).
  Future<void> switchCamera() async {
    final s = calls.session;
    if (s == null || !s.live || !s.canFlipCamera) return;
    final done = Completer<void>();
    s.cameraFlipQueue = s.cameraFlipQueue.then((_) async {
      try {
        if (calls.session != s || !s.live || !s.canFlipCamera) return;
        try {
          await s.media.switchCamera();
        } catch (_) {
          // Camera switch unsupported or busy.
        }
        if (calls.session == s) _notifyCallOnly();
      } finally {
        done.complete();
      }
    });
    await done.future;
  }

  /// [pickScreen] chooses between screens on desktop (the UI shows the list).
  Future<void> toggleScreenShare({Future<String?> Function(List<({String id, String name})> sources)? pickScreen}) async {
    final s = calls.session;
    if (s == null || !s.live) return;
    final done = Completer<void>();
    s.screenQueue = s.screenQueue.then((_) async {
      try {
        if (calls.session != s || !s.live) return;
        final want = !s.screen;
        try {
          final active = await s.media.setScreenShare(want, pickScreen: pickScreen);
          if (calls.session != s) return;
          s.screen = active;
          s.notice = null;
        } catch (_) {
          if (calls.session == s) s.notice = CallFailure.unknown;
        }
        if (calls.session == s) _notifyCallOnly();
      } finally {
        done.complete();
      }
    });
    await done.future;
  }

  void _onCallMediaChanged(CallSession s) {
    if (calls.session != s) return;
    if (s.media.peers.any((p) => !p.isLocal)) {
      s.everHadRemotePeer = true;
    }
    final status = s.media.status;
    if (status == CallMediaStatus.disconnected && s.live) {
      // Not left on purpose: the connection is gone for good.
      s.switchTimer?.cancel();
      s.state = CallState.failed;
      s.failure = CallFailure.connect;
      calls.session = null;
      calls.failed = s;
      _endNativeCallIfNeeded(s, reason: 'failed');
      unawaited(_disposeMedia(s));
      _notifyCallOnly();
      return;
    }
    s.reconnecting = status == CallMediaStatus.reconnecting;
    final signature = _callMediaSignature(s);
    if (signature == s.mediaSignature) return;
    s.mediaSignature = signature;
    if (s.mediaNotifyQueued) return;
    s.mediaNotifyQueued = true;
    // Coalesce bursts of room events (speaking, tracks, participants) into one call-scoped rebuild.
    scheduleMicrotask(() {
      s.mediaNotifyQueued = false;
      if (calls.session != s) return;
      _notifyCallOnly();
    });
  }

  /// Everything the call UI reads from the media layer, as one comparable value.
  String _callMediaSignature(CallSession s) {
    final out = StringBuffer()
      ..write(s.media.status.name)
      ..write(s.reconnecting ? '|r' : '|');
    for (final p in s.media.peers) {
      out
        ..write(p.identity)
        ..write(p.isLocal ? 'L' : 'R')
        ..write(p.micOn ? '1' : '0')
        ..write(p.camera?.mediaStreamTrack.id ?? '-')
        ..write(p.screen?.mediaStreamTrack.id ?? '-')
        ..write(p.speaking ? '1' : '0')
        ..write(p.decryptFailed ? '1' : '0')
        ..write(';');
    }
    return out.toString();
  }

  // -------------------------------------------------------------- key rotation

  /// Called when MLS membership / commit state changes. When this device's MLS epoch moved on
  /// (someone joined, left or was removed) while a call is open, derive the new call key and
  /// rotate: see [_rotateCallKey].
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
    final d = _device;
    if (calls.session != s || d == null) return;
    final Uint8List key;
    try {
      key = deriveCallKey(core, d, s.groupId, s.callIdBytes);
    } on CoreException {
      _callRemoved(s);
      return;
    }
    await s.media.installKey(key, callKeyIndex(epoch));
    s.switchTimer?.cancel();
    s.switchTimer = Timer(calls.keySwitchGrace, () {
      // Only the newest epoch is switched to; a later one has its own timer.
      if (calls.session != s || s.installedEpoch != epoch) return;
      unawaited(
        s.media
            .useKeyIndex(callKeyIndex(epoch))
            .then((_) {
              if (calls.session == s) s.sendEpoch = epoch;
            })
            .catchError((Object e, StackTrace st) {
              onBackgroundError?.call(e, st);
            }),
      );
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
    _endNativeCallIfNeeded(s, reason: 'remoteEnded');
    unawaited(_disposeMedia(s));
    _notifyCallOnly();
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
        final age = _now().difference(m.time);
        final fresh = age < _ringMaxAge && age >= const Duration(seconds: -10);
        if (live || fresh) {
          _markOngoing(c.id, callId, startedBy: m.mine ? username : m.sender);
        }
        _onRingStart(c, m, callId, live: live);
      case 'end':
        var changed = false;
        final nativeUuid = c.incomingCall?.callId == callId ? c.incomingCall?.nativeUuid : null;
        if (c.incomingCall?.callId == callId) {
          c.incomingCall = null;
          changed = true;
        }
        if (calls.ongoingByChat[c.id]?.callId == callId) {
          calls.ongoingByChat.remove(c.id);
          calls.ongoingGraceUntil.remove(c.id);
          changed = true;
        }
        calls.namesByCall.remove(callId);
        if (calls.nativeBridge.isSupported) {
          unawaited(calls.nativeBridge.dismissIncomingCall(uuid: nativeUuid ?? callId));
        }
        if (changed) {
          calls.ringTimers[c.id]?.cancel();
          _syncRingtoneState();
          _notifyCallOnly();
        }
      case 'hello':
        final dev = d['dev'];
        final ongoing = calls.ongoingByChat[c.id];
        if (ongoing != null && ongoing.callId == callId) ongoing.updatedAt = _now();
        if (dev is String && dev.isNotEmpty && dev.length <= 64 && m.sender.isNotEmpty) {
          (calls.namesByCall[callId] ??= {})[dev] = m.sender;
          _notifyCallOnly();
        }
      case 'leave':
        var changed = false;
        final dev = d['dev'];
        if (dev is String && dev.isNotEmpty) {
          final names = calls.namesByCall[callId];
          if (names != null && names.remove(dev) != null) changed = true;
        }
        final ongoing = calls.ongoingByChat[c.id];
        if (ongoing != null && ongoing.callId == callId) ongoing.updatedAt = _now();
        // The room may still have other participants; a lookup decides when it is over.
        if (changed) _notifyCallOnly();
    }
  }

  void _markOngoing(String conversationId, String callId, {String? startedBy}) {
    final prev = calls.ongoingByChat[conversationId];
    if (prev == null || prev.callId != callId) {
      calls.ongoingByChat[conversationId] = OngoingCall(
        callId: callId,
        updatedAt: _now(),
        startedBy: (startedBy == null || startedBy.isEmpty) ? null : startedBy,
      );
      calls.activeCallLookupFailed.remove(conversationId);
      _notifyCallOnly();
    } else {
      prev
        ..updatedAt = _now()
        ..startedBy ??= (startedBy == null || startedBy.isEmpty) ? null : startedBy;
    }
  }

  void _onRingStart(Conversation c, ChatMessage m, String callId, {required bool live}) {
    if (!live || m.mine || calls.session != null) return;
    if (isMuted(c.id) || isBlocked(m.sender) || c.stale || c.state != ConversationState.joined) return;
    final age = _now().difference(m.time);
    if (age >= _ringMaxAge || age < const Duration(seconds: -10)) return;
    final d = m.data ?? const <String, dynamic>{};
    final existingNativeUuid =
        c.incomingCall?.callId == callId ? c.incomingCall?.nativeUuid : null;
    c.incomingCall = IncomingCall(
      callId: callId,
      from: m.sender,
      at: m.time,
      video: d['v'] == true,
      nativeUuid: existingNativeUuid,
    );
    calls.ringTimers[c.id]?.cancel();
    calls.ringTimers[c.id] = Timer(_ringMaxAge - age, () {
      if (c.incomingCall?.callId == callId) {
        c.incomingCall = null;
        _syncRingtoneState();
        _notifyCallOnly();
      }
    });
    _syncRingtoneState();
    _notifyCallOnly();
  }

  void _syncRingtoneState() {
    final nativeOwnsRingtone = calls.nativeBridge.isSupported;
    final shouldRing =
        !_disposed &&
        foreground &&
        calls.session == null &&
        _convs.values.any((c) {
          final ring = c.incomingCall;
          if (ring == null) return false;
          // On Android/iOS, native CallStyle/CallKit already plays the system ringtone
          // for push-triggered calls; suppress the in-app ringtone to prevent double ringing.
          if (nativeOwnsRingtone && ring.nativeUuid != null) return false;
          return true;
        });
    if (shouldRing) {
      unawaited(_messageSounds.startRingtone());
    } else {
      unawaited(_messageSounds.stopRingtone());
    }
  }

  /// Ignoring a ring only dismisses it on this device.
  void dismissIncomingCall(Conversation c, {bool fromNative = false}) {
    final nativeUuid = c.incomingCall?.nativeUuid;
    calls.ringTimers[c.id]?.cancel();
    c.incomingCall = null;
    if (!fromNative && nativeUuid != null && calls.nativeBridge.isSupported) {
      unawaited(calls.nativeBridge.dismissIncomingCall(uuid: nativeUuid));
    }
    _syncRingtoneState();
    _notifyCallOnly();
  }
}
