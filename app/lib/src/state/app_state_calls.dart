// Calls: joining, leaving, the end-to-end key of each call (one per MLS epoch), and ringing.
// Part of [YapApp] (see app_state.dart). The media itself is behind [CallMedia].
//
// Ringing and the who-is-who of a call travel as ordinary encrypted control messages:
//   {ctl:'call', cd:{id, e:'start'}}   a call started in this chat (rings live recipients)
//   {ctl:'call', cd:{id, e:'end'}}     the last participant ended it (clears the ring)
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
    if (changed && !_disposed) notifyListeners();
  }

  /// Asks the server for the active call in [conversationId] and updates [calls.ongoingByChat].
  /// The lookup is cached for a few seconds unless [force]. A failed lookup marks the chat in
  /// [calls.activeCallLookupFailed] but never clears a known call: the caller cannot mistake it
  /// for "no call".
  Future<void> refreshActiveCall(String conversationId, {bool force = false}) async {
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
        if (prev != null) {
          calls.ongoingByChat.remove(conversationId);
          changed = true;
        }
      } else if (prev?.callId != activeId) {
        calls.ongoingByChat[conversationId] = OngoingCall(callId: activeId, updatedAt: _now());
        changed = true;
      } else {
        prev!.updatedAt = _now();
      }
      if (changed) notifyListeners();
    } on ApiException catch (e) {
      if (!current()) return;
      if (e.status == 404) {
        calls.enabled = false;
        calls.activeCallLookupFailed.add(conversationId);
        notifyListeners();
        return;
      }
      if (!callsEnabled) return;
      final added = calls.activeCallLookupFailed.add(conversationId);
      if (added) notifyListeners();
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
    await refreshActiveCall(c.id, force: true);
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
      await _send(c, ctl: 'call', data: {'id': callId, 'e': 'start'});
      await _send(c, body: username == null ? callStartedLineUnknown : callStartedLine(username!), ctl: 'sys');
    } on ApiException {
      // The call is up even if the ring could not be sent.
    }
  }

  bool _joinAbandoned(CallSession session) => _disposed || !identical(calls.session, session);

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
      throw ApiException(0, CallText.errAlreadyIn);
    }
    final callIdBytes = decodeCallId(callId);
    if (callIdBytes == null) throw ApiException(0, CallText.errBrokenLink);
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
      throw ApiException(403, CallText.errRemoved);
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
    } catch (e) {
      final owner = identical(calls.session, session) && !_disposed;
      if (owner) calls.session = null;
      await _disposeMedia(session);
      if (!owner) return;
      if (e is ApiException && e.status == 404) calls.enabled = false;
      notifyListeners();
      if (e is ApiException) {
        throw ApiException(e.status, e.status == 404 ? CallText.errDisabled : e.message, cause: e.cause);
      }
      throw ApiException(0, CallText.errConnect, cause: e);
    }
    if (_joinAbandoned(session)) {
      await _disposeMedia(session);
      return;
    }

    try {
      await media.connect(
        url: _callUrl(),
        token: token,
        key: key,
        keyIndex: callKeyIndex(epoch),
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
      await _disposeMedia(session);
      if (!owner) return;
      notifyListeners();
      throw ApiException(0, CallText.errConnect, cause: e);
    }
    if (_joinAbandoned(session)) {
      await _disposeMedia(session);
      return;
    }

    session
      ..installedEpoch = epoch
      ..sendEpoch = epoch
      ..state = CallState.connected;
    calls.namesByCall.putIfAbsent(callId, () => {});
    calls.ongoingByChat[c.id] = OngoingCall(callId: callId, updatedAt: _now());
    calls.activeCallLookupFailed.remove(c.id);
    notifyListeners();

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
    notifyListeners();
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
  Future<void> leaveCall() async {
    final s = calls.session;
    if (s == null) return;
    final othersRemain = s.media.peers.any((p) => !p.isLocal);
    calls.session = null;
    s.switchTimer?.cancel();
    if (othersRemain) {
      final ongoing = calls.ongoingByChat[s.conversationId];
      if (ongoing != null && ongoing.callId == s.callId) ongoing.updatedAt = _now();
    } else {
      calls.namesByCall.remove(s.callId);
      if (calls.ongoingByChat[s.conversationId]?.callId == s.callId) {
        calls.ongoingByChat.remove(s.conversationId);
      }
    }
    // Close the call UI at once; the control message and media teardown follow.
    notifyListeners();
    final c = _convs[s.conversationId];
    try {
      if (c != null && !c.stale && c.state == ConversationState.joined) {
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
    final done = Completer<void>();
    s.micQueue = s.micQueue.then((_) async {
      try {
        if (calls.session != s || !s.live) return;
        final want = !s.mic;
        try {
          await s.media.setMicrophone(want);
          if (calls.session != s) return;
          s.mic = want;
          s.notice = null;
        } catch (_) {
          if (calls.session == s) s.notice = CallFailure.noMicrophone;
        }
        if (calls.session == s) notifyListeners();
      } finally {
        done.complete();
      }
    });
    await done.future;
  }

  Future<void> toggleCamera() async {
    final s = calls.session;
    if (s == null || !s.live) return;
    final done = Completer<void>();
    s.cameraQueue = s.cameraQueue.then((_) async {
      try {
        if (calls.session != s || !s.live) return;
        final want = !s.camera;
        try {
          await s.media.setCamera(want);
          if (calls.session != s) return;
          s.camera = want;
          s.notice = null;
        } catch (_) {
          if (calls.session == s) s.notice = CallFailure.unknown;
        }
        if (calls.session == s) notifyListeners();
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
        if (calls.session == s) notifyListeners();
      } finally {
        done.complete();
      }
    });
    await done.future;
  }

  void _onCallMediaChanged(CallSession s) {
    if (calls.session != s) return;
    final status = s.media.status;
    if (status == CallMediaStatus.disconnected && s.live) {
      // Not left on purpose: the connection is gone for good.
      s.switchTimer?.cancel();
      s.state = CallState.failed;
      s.failure = CallFailure.connect;
      calls.session = null;
      calls.failed = s;
      unawaited(_disposeMedia(s));
      notifyListeners();
      return;
    }
    s.reconnecting = status == CallMediaStatus.reconnecting;
    final signature = _callMediaSignature(s);
    if (signature == s.mediaSignature) return;
    s.mediaSignature = signature;
    if (s.mediaNotifyQueued) return;
    s.mediaNotifyQueued = true;
    // Coalesce bursts of room events (speaking, tracks, participants) into one rebuild.
    scheduleMicrotask(() {
      s.mediaNotifyQueued = false;
      if (calls.session != s) return;
      notifyListeners();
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
        _markOngoing(c.id, callId, startedBy: m.mine ? username : m.sender);
        _onRingStart(c, m, callId, live: live);
      case 'end':
        var changed = false;
        if (c.incomingCall?.callId == callId) {
          c.incomingCall = null;
          changed = true;
        }
        if (calls.ongoingByChat[c.id]?.callId == callId) {
          calls.ongoingByChat.remove(c.id);
          changed = true;
        }
        calls.namesByCall.remove(callId);
        if (changed) {
          calls.ringTimers[c.id]?.cancel();
          notifyListeners();
        }
      case 'hello':
        final dev = d['dev'];
        final ongoing = calls.ongoingByChat[c.id];
        if (ongoing != null && ongoing.callId == callId) ongoing.updatedAt = _now();
        if (dev is String && dev.isNotEmpty && dev.length <= 64 && m.sender.isNotEmpty) {
          (calls.namesByCall[callId] ??= {})[dev] = m.sender;
          notifyListeners();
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
        if (changed) notifyListeners();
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
      notifyListeners();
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
