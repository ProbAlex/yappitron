// Booting, signing up and in, the device and its keys: part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppSession on YapApp {
  // ---------------------------------------------------------------- boot

  Future<void> boot() async {
    await device.load();
    final saved = await store.getString('server_url');
    if (saved != null && saved != _serverUrl) _useServer(saved);
    final user = await store.getString('last_user');
    final token = user == null ? null : await store.getSecret('session.$user');
    if (user != null && token != null) {
      api.token = token;
      try {
        await _enterSession(await api.me());
        return;
      } on ApiException catch (e) {
        if (e.isUnauthorized) await store.deleteSecret('session.$user');
        api.token = null;
      }
    }
    phase = Phase.signedOut;
    notifyListeners();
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
    _useServer(clean);
    await store.putString('server_url', clean);
    notifyListeners();
  }

  // ------------------------------------------------- signup / login / reset

  Future<void> requestCode(String purpose, String email) => api.requestCode(purpose, email.trim());

  Future<String> verifyCode(String purpose, String email, String code) =>
      api.verifyCode(purpose, email.trim(), code.trim());

  Future<void> finishSignup({required String ticket, required String username, required String password}) async {
    final name = _canonical(username);
    final start = core.authRegisterStart(password);
    final response = await api.registrationStart('signup', ticket, start.request, username: name);
    final upload = core.authRegisterFinish(start.state, password, name, api.serverId, response);
    await api.registrationFinish('signup', ticket, upload, username: name);
    await login(name, password);
  }

  /// Set a new password after verifying the email. Returns the account's username.
  Future<String> finishReset({required String ticket, required String password}) async {
    final start = core.authRegisterStart(password);
    final r = await api.resetStart(ticket, start.request);
    final upload = core.authRegisterFinish(start.state, password, r.username, api.serverId, r.response);
    await api.registrationFinish('reset', ticket, upload);
    return r.username;
  }

  Future<void> login(String usernameInput, String password) async {
    final name = _canonical(usernameInput);
    final start = core.authLoginStart(password);
    final r = await api.loginStart(name, start.request);
    final ({Uint8List finalization, Uint8List sessionKey}) finish;
    try {
      finish = core.authLoginFinish(start.state, password, name, api.serverId, r.response);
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
    await pushOnSignOut();
    await _teardownSession();
    final user = username;
    if (user != null) await store.deleteSecret('session.$user');
    api.token = null;
    username = null;
    phase = Phase.signedOut;
    notifyListeners();
  }

  // -------------------------------------------------------------- session

  Future<void> _enterSession(String name) async {
    username = name;
    notice = null;
    _localKey = await store.secretKey('local.$name');
    await _attachDevice(name);
    await _loadLocal(name);
    await _loadSettingsLocal(name);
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
    notifyListeners();
    unawaited(loadCallsConfig());
    if (_rt == null) _startRealtime();
    unawaited(pushOnSignedIn());
    await _ensureKeyPackages();
    await _loadPendingLinks();
    final sync = _enqueue(_refresh);
    if (waitForSync) await sync;
    unawaited(_backfillArchive());
  }

  /// Once per installation, upload everything this device already holds to the archive
  /// (idempotent), so devices added later can read history written before the archive existed.
  Future<void> _backfillArchive() async {
    final name = username;
    if (name == null || _histKey == null || await store.getString('archived.$name') != null) return;
    for (final c in _convs.values) {
      if (c.stale) continue;
      for (final m in c.messages) {
        _archiveQueue.add((conv: c.id, message: m));
      }
    }
    await _flushArchive();
    if (_archiveQueue.isEmpty) await store.putString('archived.$name', '1');
  }

  Future<void> _teardownSession() async {
    unawaited(_messageSounds.stop());
    _approvalTimer?.cancel();
    _approvalTimer = null;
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
    settings = AppSettings();
    _lookupCache.clear();
    _sync.reset();
    blockedUsernames = <String>{};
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

  /// Delete everything this installation stored for [name] (used when the device was removed).
  Future<void> _wipeLocal(String name) async {
    if (_device != null) core.deviceFree(_device!);
    _device = null;
    _deviceId = null;
    _histKey = null;
    final sealed = await store.getBytes('convs.$name');
    if (sealed != null && _localKey != null) {
      try {
        final list = jsonDecode(utf8.decode(core.vaultOpen(_localKey!, 'convs:$name', sealed))) as List;
        for (final j in list.cast<Map<String, dynamic>>()) {
          await store.delete('msgs.$name.${j['id']}');
        }
      } on CoreException {
        // Unreadable already; nothing more to find.
      }
    }
    for (final k in ['device.$name', 'deviceid.$name', 'convs.$name', 'archived.$name', 'settings.$name', 'prefs.linkPreviews.$name']) {
      await store.delete(k);
    }
    for (final s in ['hist.$name', 'link.$name']) {
      await store.deleteSecret(s);
    }
    _convs.clear();
  }

  Future<void> _ensureKeyPackages() async {
    try {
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
