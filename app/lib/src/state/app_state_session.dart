// Booting, signing up and in, the device and its keys: part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppSession on YapApp {
  // ---------------------------------------------------------------- boot

  Future<void> boot() async {
    try {
      try {
        await device.load();
      } catch (e, st) {
        onBackgroundError?.call(e, st);
      }
      unawaited(initNativeCalls());
      final saved = await store.getString('server_url');
      if (saved != null && saved != _serverUrl) _useServer(saved);
      final user = await store.getString('last_user');
      String? token;
      if (user != null) {
        try {
          token = await store.getSecret('session.$user');
        } catch (e, st) {
          onBackgroundError?.call(e, st);
        }
      }
      if (user != null && token != null) {
        api.token = token;
        final hasCachedDevice = await store.getString('deviceid.$user') != null;
        try {
          // When local history is already on this device, cap the initial online probe so a flaky
          // mobile network opens cached chats quickly instead of spinning for 60 seconds.
          final me = await api.me(
            timeout: hasCachedDevice ? const Duration(seconds: 8) : null,
            retry: hasCachedDevice ? false : null,
          );
          await _enterSession(me);
          return;
        } on ApiException catch (e) {
          if (e.isUnauthorized) {
            await store.deleteSecret('session.$user');
            api.token = null;
          } else if (e.status == 0) {
            // Server unreachable: stay signed in offline with cached local history instead of
            // kicking the user out to the sign-in screen. Realtime reconnects automatically.
            if (await _tryEnterOfflineSession(user)) return;
            api.token = null;
          } else {
            api.token = null;
          }
        }
      }
    } on StorageTransientException catch (e, st) {
      // Transient IndexedDB/storage hiccup: recover cleanly without wiping local keys or state.
      onBackgroundError?.call(e, st);
      try {
        await _teardownSession();
      } catch (_) {}
      api.token = null;
      username = null;
      notice ??= 'Local storage is temporarily busy. Please reload or sign in again.';
    } catch (e, st) {
      // Never leave the app stranded on the booting spinner if storage or crypto threw unexpectedly.
      onBackgroundError?.call(e, st);
      try {
        await _teardownSession();
      } catch (_) {}
      api.token = null;
      username = null;
      notice ??= 'Could not restore your saved session on this device. Please sign in again.';
    }
    if (phase == Phase.booting) {
      phase = Phase.signedOut;
      _notifyStateChange();
    }
  }

  /// Opens an already-provisioned local session while offline (server unreachable during boot).
  Future<bool> _tryEnterOfflineSession(String name) async {
    final blob = await store.getBytes('device.$name');
    final savedId = await store.getString('deviceid.$name');
    if (blob == null || savedId == null) return false;
    username = name;
    notice = null;
    _localKey = await store.secretKey('local.$name');
    await device.setActiveUser(name);
    try {
      _device = core.deviceImport(blob, _localKey!);
    } on CoreException {
      username = null;
      _localKey = null;
      await device.setActiveUser(null);
      return false;
    }
    _deviceId = savedId;
    _deviceState = DeviceState.approved;
    await _loadHistoryKey(name);
    if (_histKey == null) {
      if (_device != null) core.deviceFree(_device!);
      _device = null;
      _deviceId = null;
      username = null;
      _localKey = null;
      await device.setActiveUser(null);
      return false;
    }
    await _loadLocal(name);
    await _loadSettingsLocal(name);
    await _loadAvatarIndex(name);
    await migrateLegacyMutes();
    unawaited(_enforceDeleted());
    final acquired = await _tabLock.acquire(name, onLost: _onTabLockLost);
    _multiTabConflict = !acquired;
    phase = Phase.signedIn;
    linkFingerprint = null;
    link = RealtimeStatus.offline;
    _notifyStateChange();
    _armExpiry();
    if (!_multiTabConflict) {
      _startPushListeners();
      if (_rt == null) _startRealtime();
      unawaited(loadCallsConfig());
      unawaited(
        _consumePendingNativeCall().catchError((Object e, StackTrace st) {
          onBackgroundError?.call(e, st);
        }),
      );
    }
    return true;
  }

  void _useServer(String url) {
    api.close();
    _serverUrl = url;
    api = ApiClient(url);
  }

  Future<void> setServerUrl(String url) async {
    final clean = url.trim();
    final uri = Uri.tryParse(clean);
    if (uri == null || !(uri.isScheme('https') || uri.isScheme('http')) || uri.host.isEmpty) {
      throw ApiException(0, 'Enter a full address like https://chat.example.com');
    }
    final isLoopback = uri.host == '127.0.0.1' || uri.host == 'localhost' || uri.host == '::1';
    if (!kDebugMode && !uri.isScheme('https') && !isLoopback) {
      throw ApiException(0, 'Server address must use https://');
    }
    _useServer(clean);
    await store.putString('server_url', clean);
    _notifyStateChange();
  }

  // ------------------------------------------------- signup / login / reset

  Future<void> requestCode(String purpose, String email) => api.requestCode(purpose, email.trim());

  Future<String> verifyCode(String purpose, String email, String code) =>
      api.verifyCode(purpose, email.trim(), code.trim());

  Future<void> finishSignup({required String ticket, required String username, required String password}) async {
    final name = _canonical(username);
    final start = await core.authRegisterStartAsync(password);
    final response = await api.registrationStart('signup', ticket, start.request, username: name);
    final upload = await core.authRegisterFinishAsync(start.state, password, name, api.serverId, response);
    await api.registrationFinish('signup', ticket, upload, username: name);
    await login(name, password);
  }

  /// Set a new password after verifying the email. Returns the account's username.
  Future<String> finishReset({required String ticket, required String password}) async {
    final start = await core.authRegisterStartAsync(password);
    final r = await api.resetStart(ticket, start.request);
    final upload = await core.authRegisterFinishAsync(start.state, password, r.username, api.serverId, r.response);
    await api.registrationFinish('reset', ticket, upload);
    return r.username;
  }

  Future<void> login(String usernameInput, String password) async {
    final name = _canonical(usernameInput);
    final start = await core.authLoginStartAsync(password);
    final r = await api.loginStart(name, start.request);
    final ({Uint8List finalization, Uint8List sessionKey}) finish;
    try {
      finish = await core.authLoginFinishAsync(start.state, password, name, api.serverId, r.response);
    } on CoreException {
      throw ApiException(401, 'Wrong username or password');
    }
    api.token = await api.loginFinish(r.loginId, finish.finalization);
    await store.putSecret('session.$name', api.token!);
    await store.putString('last_user', name);
    await _enterSession(name);
  }

  String _canonical(String input) {
    try {
      return core.usernameCanonicalize(input.trim());
    } on CoreException catch (e) {
      throw ApiException(0, e.message);
    }
  }

  Future<void> logout() async {
    await flushPendingSaves();
    await pushOnSignOut();
    try {
      if (api.token != null) await api.logout();
    } on ApiException {
      // Offline or already revoked: continue local sign-out.
    }
    await _teardownSession();
    final user = username;
    if (user != null) await store.deleteSecret('session.$user');
    await device.setActiveUser(null);
    api.token = null;
    username = null;
    phase = Phase.signedOut;
    _notifyStateChange();
  }

  // -------------------------------------------------------------- session

  void _onTabLockLost() {
    if (_disposed) return;
    _multiTabConflict = true;
    final rt = _rt;
    _rt = null;
    if (rt != null) unawaited(rt.close());
    link = RealtimeStatus.offline;
    _notifyStateChange(mlsChanged: false);
  }

  /// Takes over the active browser tab lock for the signed-in account, reloads the latest MLS
  /// state from local storage (in case the previous tab advanced epochs), and resumes syncing.
  Future<void> takeOverSession() async {
    final name = username;
    if (_disposed || name == null) return;
    final acquired = await _tabLock.takeOver(name, onLost: _onTabLockLost);
    if (!acquired || _disposed || username != name) return;
    _multiTabConflict = false;
    final key = _localKey;
    if (_device == null) {
      await _attachDevice(name);
      await _loadLocal(name);
      await _loadSettingsLocal(name);
      await _loadAvatarIndex(name);
      await migrateLegacyMutes();
      unawaited(_enforceDeleted());
    } else if (key != null) {
      final blob = await store.getBytes('device.$name');
      if (blob != null) {
        try {
          final nextDevice = core.deviceImport(blob, key);
          if (_device != null) core.deviceFree(_device!);
          _device = nextDevice;
        } on CoreException {
          // Keep existing in-memory device if reload failed.
        }
      }
      await _loadLocal(name);
      await _loadAvatarIndex(name);
    }
    if (_deviceState == DeviceState.pending || _histKey == null) {
      await _beginAwaitingApproval();
    } else {
      await _becomeActive();
    }
  }

  Future<void> _enterSession(String name) async {
    username = name;
    notice = null;
    _localKey = await store.secretKey('local.$name');
    await device.setActiveUser(name);
    final acquired = await _tabLock.acquire(name, onLost: _onTabLockLost);
    _multiTabConflict = !acquired;
    if (_multiTabConflict) {
      // Another tab currently owns MLS state for this account. Load local cache read-only and
      // pause realtime/sync until the user explicitly calls takeOverSession().
      await _loadLocal(name);
      await _loadSettingsLocal(name);
      await _loadAvatarIndex(name);
      phase = Phase.signedIn;
      link = RealtimeStatus.offline;
      _notifyStateChange(mlsChanged: false);
      return;
    }
    await _attachDevice(name);
    await _loadLocal(name);
    await _loadSettingsLocal(name);
    await _loadAvatarIndex(name);
    await migrateLegacyMutes();
    unawaited(_enforceDeleted());
    if (_deviceState == DeviceState.pending || _histKey == null) {
      await _beginAwaitingApproval();
    } else {
      await _becomeActive();
    }
  }

  /// The device can read and send: start syncing.
  ///
  /// [waitForSync]: wait for the first sync to finish. Must be false when called from inside the
  /// event queue (for example while handling the "approved" event): the sync is queued BEHIND
  /// the running event, so waiting for it there would never finish.
  Future<void> _becomeActive({bool waitForSync = true}) async {
    phase = Phase.signedIn;
    linkFingerprint = null;
    _notifyStateChange();
    unawaited(loadCallsConfig());
    if (_rt == null) _startRealtime();
    _pushSessionInit[this] = true;
    unawaited(pushOnSignedIn());
    await _ensureKeyPackages();
    await _loadPendingLinks();
    final sync = _enqueue(_refresh);
    if (waitForSync) await sync;
    unawaited(_backfillArchive());
    unawaited(
      _consumePendingNativeCall().catchError((Object e, StackTrace st) {
        onBackgroundError?.call(e, st);
      }),
    );
  }

  /// Once per installation, upload everything this device already holds to the archive
  /// (idempotent), so devices added later can read history written before the archive existed.
  Future<void> _backfillArchive() async {
    final name = username;
    if (name == null || _histKey == null || await store.getString('archived.$name') != null) return;
    for (final c in _convs.values.toList()) {
      if (c.stale || c.state == ConversationState.declined) continue;
      await ensureMessagesLoaded(c.id);
      for (final m in c.messages) {
        _archiveQueue.add((conv: c.id, message: m));
      }
    }
    await _flushArchive();
    if (_archiveQueue.isEmpty) await store.putString('archived.$name', '1');
  }

  Future<void> _teardownSession() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    _convsDirty = false;
    _dirtyMsgConvs.clear();
    _cancelQueuedBlobLoads();
    _outboxQueues.clear();
    await _tabLock.release();
    _multiTabConflict = false;
    unawaited(_messageSounds.stop());
    _approvalTimer?.cancel();
    _approvalTimer = null;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    // A delete still in its undo window keeps its stored intent: it commits on the next start.
    _deleteTimer?.cancel();
    _deleteTimer = null;
    pendingDelete = null;
    _receiptTimer.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    for (final t in _draftExpiry.values) {
      t.cancel();
    }
    _draftExpiry.clear();
    for (final d in _drafts.values) {
      d.timer?.cancel();
    }
    _drafts.clear();
    // Tear down any active or ringing calls so nothing leaks across accounts/sessions.
    for (final timer in calls.ringTimers.values) {
      timer.cancel();
    }
    calls.ringTimers.clear();
    final active = calls.session;
    if (active != null) {
      calls.session = null;
      active.switchTimer?.cancel();
      if (active.nativeUuid != null) {
        unawaited(calls.nativeBridge.reportCallEnded(uuid: active.nativeUuid!, reason: 'localEnded'));
      }
      await _disposeMedia(active);
    }
    if (calls.callKitModeActive) {
      calls.callKitModeActive = false;
      calls.nativeAudioActivated = false;
      unawaited(LiveKitCallMedia.releaseCallKitAudio());
    }
    calls.failed = null;
    calls.ongoingByChat.clear();
    calls.ongoingGraceUntil.clear();
    calls.namesByCall.clear();
    calls.activeCallLookupFailed.clear();
    calls.activeCallCheckedAt.clear();
    calls.activeCallLookupGeneration.clear();
    calls.enabled = null;
    calls.callsConfigFailures = 0;
    calls.callsConfigAttemptedAt = null;
    calls.pendingNativeCall = null;
    _pushSessionInit[this] = false;
    push.configLoaded = false;
    push.config = null;
    push._lastSyncedVoipKey = null;
    settings = AppSettings();
    _lookupCache.clear();
    _sync.reset();
    blockedUsernames = <String>{};
    _blobCache.clear();
    _blobCacheBytes = 0;
    _blobLoading.clear();
    _clearAvatarMemoryState();
    busy.clear();
    pendingPreview.value = null;
    _loadingMessages.clear();
    _notifiedRevisions.clear();
    await _rt?.close();
    _rt = null;
    if (_device != null) core.deviceFree(_device!);
    _device = null;
    _deviceId = null;
    _histKey = null;
    _linkKeys = null;
    _linking = false;
    _convs.clear();
    _archiveQueue.clear();
    pendingLinks = [];
    recoveryKeyToShow = null;
    linkFingerprint = null;
    openConversationId = null;
    syncPushActiveConversation();
    link = RealtimeStatus.offline;
  }

  /// Restore this installation's device (keys + MLS state) or register a new one.
  Future<void> _attachDevice(String name) async {
    final blob = await store.getBytes('device.$name');
    final savedId = await store.getString('deviceid.$name');
    if (blob != null && savedId != null) {
      try {
        _device = core.deviceImport(blob, _localKey!);
        _deviceId = savedId;
        final status = await api.attachDevice(savedId);
        _deviceState = status == 'approved' ? DeviceState.approved : DeviceState.pending;
        await _loadHistoryKey(name);
        if (_deviceState == DeviceState.approved) await _ensureHistoryKey(name);
        return;
      } on CoreException {
        // Local device blob could not be decrypted (for example after an OS backup restore reset
        // the keystore key): wipe unreadable local state and register cleanly as a new device.
        await _wipeLocal(name);
        notice = 'This device could not read its saved keys, so it signed in again as a new device.';
      } on ApiException catch (e) {
        // 403: removed from the account. 404: the server no longer knows it. Either way the
        // local copy is useless: start over as a new device.
        if (e.status != 403 && e.status != 404) rethrow;
        await _wipeLocal(name);
        notice = 'This device was removed from your account, so it signed in again as a new device.';
      }
    }
    _device = core.deviceNew('$name/${newUuid()}');
    final created = await api.createDevice(deviceLabel);
    _deviceId = created.id;
    _deviceState = created.status == 'approved' ? DeviceState.approved : DeviceState.pending;
    await store.putString('deviceid.$name', _deviceId!);
    await _saveDevice();
    if (_deviceState == DeviceState.approved) await _ensureHistoryKey(name);
  }

  /// An approved device needs the account's history key. Normally it already has it. If not:
  /// when the server has no recovery key for the account yet (a brand-new account, or one that
  /// predates this feature) this device creates the key and a recovery key; if the server does
  /// have one, the key was lost here and must be restored from the recovery key.
  Future<void> _ensureHistoryKey(String name) async {
    if (_histKey != null) return;
    if (await api.accountKeys() != null) return; // exists elsewhere: needsHistoryKey
    _histKey = randomBytes(32);
    try {
      await _issueRecoveryKey(replace: false);
    } on ApiException catch (e) {
      _histKey = null;
      if (e.status == 409) return; // another device created it a moment ago: restore from it
      rethrow;
    }
    await store.putSecret('hist.$name', base64.encode(_histKey!));
  }

  Future<void> _loadHistoryKey(String name) async {
    final s = await store.getSecret('hist.$name');
    _histKey = s == null ? null : base64.decode(s);
  }

  /// Delete everything this installation stored for [name] (used when the device was removed or
  /// the account was deleted).
  Future<void> _wipeLocal(String name) async {
    if (_device != null) core.deviceFree(_device!);
    _device = null;
    _deviceId = null;
    _histKey = null;
    final sealed = await store.getBytes('convs.$name');
    if (sealed != null && _localKey != null) {
      try {
        final list = jsonDecode(utf8.decode(await core.vaultOpenAsync(_localKey!, 'convs:$name', sealed))) as List;
        for (final j in list.cast<Map<String, dynamic>>()) {
          final id = j['id'];
          if (id is String) {
            await store.delete('msgs.$name.$id');
            for (final p in (j['mp'] as List?) ?? const []) {
              if (p is int) await store.delete('msgs.$name.$id.p$p');
            }
          }
        }
      } on CoreException {
        // Unreadable already; nothing more to find.
      }
    }
    for (final k in [
      'device.$name',
      'deviceid.$name',
      'convs.$name',
      'archived.$name',
      'settings.$name',
      'prefs.linkPreviews.$name',
      'archive_erase.$name',
      'pending_delete.$name',
      'device.push.$name',
      'device.pushPromptDismissed.$name',
      'device.pushOptedOut.$name',
    ]) {
      await store.delete(k);
    }
    for (final s in ['hist.$name', 'link.$name']) {
      await store.deleteSecret(s);
    }
    await _wipeAvatarsLocal(name);
    _convs.clear();
  }

  Future<void> _ensureKeyPackages() async {
    try {
      if (_device == null) return;
      if (await api.keyPackageCount() >= _minKeyPackages) return;
      final packages = [for (var i = 0; i < _newKeyPackages; i++) core.keyPackage(_device!)];
      // The private halves live in the device state: persist them BEFORE publishing.
      await _saveDevice();
      await api.putKeyPackages(packages);
    } on ApiException {
      // Not fatal; retried on the next start.
    }
  }
}
