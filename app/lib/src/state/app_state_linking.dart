// Waiting for approval and approving other devices: part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppLinking on YapApp {
  // ----------------------------------------------- waiting for approval

  Future<void> _beginAwaitingApproval() async {
    phase = Phase.awaitingApproval;
    linkFingerprint = null;
    if (_deviceState == DeviceState.pending) {
      // The link key must survive restarts: the approval may arrive while the app is closed.
      final stored = await store.getSecret('link.$username');
      if (stored != null) {
        final b = base64.decode(stored);
        _linkKeys = (secret: Uint8List.sublistView(b, 0, 32), public: Uint8List.sublistView(b, 32, 64));
      } else {
        _linkKeys = core.linkKeypair();
        await store.putSecret('link.$username', base64.encode([..._linkKeys!.secret, ..._linkKeys!.public]));
      }
      linkFingerprint = core.fingerprint(core.deviceSigner(_device!), _linkKeys!.public);
      await _ensureKeyPackages();
      try {
        await api.linkRequest(_linkKeys!.public);
      } on ApiException {
        // Retried on the next tick below.
      }
      _startRealtime();
      _approvalTimer?.cancel();
      _approvalTimer = Timer.periodic(_approvalPoll, (_) => _checkApproval());
    }
    notifyListeners();
  }

  Future<void> _checkApproval() async {
    if (phase != Phase.awaitingApproval || _linking || _deviceState != DeviceState.pending) return;
    try {
      if (await api.deviceStatus() == 'approved') {
        await _completeLinking();
      } else {
        await _ensureKeyPackages(); // approvers use up one per conversation
      }
    } on ApiException catch (e) {
      if (e.status == 401 || e.status == 403) await _handleRevoked();
    }
  }

  /// This device was approved: open the bundle the approving device sealed to our link key.
  Future<void> _completeLinking() async {
    if (_linking || _linkKeys == null) return;
    _linking = true;
    try {
      final sealed = await api.bundle();
      if (sealed == null) return;
      _histKey = core.linkOpen(_linkKeys!.secret, sealed);
      await store.putSecret('hist.$username', base64.encode(_histKey!));
      await api.deleteBundle();
      await store.deleteSecret('link.$username');
      _approvalTimer?.cancel();
      _approvalTimer = null;
      _linkKeys = null;
      _deviceState = DeviceState.approved;
      // Called from the event queue (the "approved" push) as well as from the poll timer.
      await _becomeActive(waitForSync: false);
    } on CoreException {
      throw ApiException(0, 'Could not open the approval from your other device. Ask it to approve again.');
    } finally {
      _linking = false;
    }
  }

  /// "I lost my other devices": prove possession of the recovery key. This device becomes the
  /// account's only device and gets the history key back. Existing conversations stay readable
  /// (from the archive) but this device is not part of their encryption groups, so talking again
  /// means starting new chats.
  Future<void> recoverWithKey(String text) async {
    final key = decodeRecoveryKey(text);
    if (key == null) {
      throw ApiException(0, 'That is not a recovery key. It is 52 letters and digits in groups of four.');
    }
    final wrapped = await api.recover(core.deriveKey(key, _recoveryAuthLabel));
    try {
      _histKey = core.vaultOpen(key, 'hist-key', wrapped);
    } on CoreException {
      throw ApiException(0, 'That recovery key does not match this account.');
    }
    await store.putSecret('hist.$username', base64.encode(_histKey!));
    await store.deleteSecret('link.$username');
    _approvalTimer?.cancel();
    _approvalTimer = null;
    _linkKeys = null;
    _deviceState = DeviceState.approved;
    await _becomeActive();
    // Whoever saw the old recovery key text gets no further use of it.
    await _issueRecoveryKey();
  }

  /// Create a recovery key (wrapping the current history key) and queue it for display.
  /// [replace]: replace the account's existing recovery key (otherwise only create the first).
  Future<void> _issueRecoveryKey({bool replace = true}) async {
    final key = randomBytes(32);
    await api.putAccountKeys(
      wrappedHistoryKey: core.vaultSeal(key, 'hist-key', _histKey!),
      recoveryAuth: core.deriveKey(key, _recoveryAuthLabel),
      replace: replace,
    );
    recoveryKeyToShow = encodeRecoveryKey(key);
    notifyListeners();
  }

  /// For the Devices screen: replace the recovery key.
  Future<void> createNewRecoveryKey() => _issueRecoveryKey();

  /// This (approved) device lost the account's history key: get it back from the recovery key.
  /// Unlike [recoverWithKey] this signs nothing out.
  Future<void> restoreHistoryKey(String text) async {
    final key = decodeRecoveryKey(text);
    if (key == null) {
      throw ApiException(0, 'That is not a recovery key. It is 52 letters and digits in groups of four.');
    }
    final wrapped = await api.accountKeys();
    if (wrapped == null) throw ApiException(404, 'This account has no recovery key.');
    try {
      _histKey = core.vaultOpen(key, 'hist-key', wrapped);
    } on CoreException {
      throw ApiException(0, 'That recovery key does not match this account.');
    }
    await store.putSecret('hist.$username', base64.encode(_histKey!));
    await _becomeActive();
  }

  /// The UI has displayed the recovery key to the person; forget it.
  void recoveryKeyShown() {
    recoveryKeyToShow = null;
    notifyListeners();
  }

  // ------------------------------------------------ approving other devices

  Future<void> _loadPendingLinks() async {
    if (_deviceState != DeviceState.approved) return;
    try {
      pendingLinks = [
        for (final d in await api.pendingDevices()) PendingLink(id: d.id, name: d.name, linkPub: d.linkPub),
      ];
      notifyListeners();
    } on ApiException {
      // Offline; refreshed when the connection returns.
    }
  }

  Future<List<DeviceDto>> listDevices() => api.devices();

  /// Step 1 of approving a new device: take one of its key packages and compute the code the
  /// person compares with the new device's screen. The code covers both the key the new device
  /// will use in conversations and the key secrets are sealed to, so a server that swapped
  /// either would produce a different code.
  Future<ApprovalPreview> prepareApproval(PendingLink l) async {
    final kp = await api.takeDeviceKeyPackage(l.id);
    final signer = core.keyPackageSigner(kp);
    return ApprovalPreview(link: l, keyPackage: kp, signer: signer, fingerprint: core.fingerprint(signer, l.linkPub));
  }

  /// Step 2, once the person confirmed the codes match: add the device to every conversation,
  /// then hand it the history key.
  Future<void> approve(ApprovalPreview p) async {
    await _exclusive(() async {
      await _archiveEverything();
      Uint8List? keyPackage = p.keyPackage; // the first conversation uses the package that was checked
      for (final c in conversations.where((c) => c.state == ConversationState.joined && !c.stale)) {
        try {
          await _addDeviceTo(c, p, keyPackage);
        } on CoreException catch (e, st) {
          onBackgroundError?.call(e, st); // a conversation this device cannot add to is skipped
        }
        keyPackage = null;
      }
      await api.approveDevice(p.link.id, core.linkSeal(p.link.linkPub, _histKey!));
    });
    pendingLinks = pendingLinks.where((l) => l.id != p.link.id).toList();
    notifyListeners();
  }

  /// Add [p]'s device to [c] with an MLS commit. If another member committed first the server
  /// refuses (409); catch up with the log and try again on the new group state.
  Future<void> _addDeviceTo(Conversation c, ApprovalPreview p, Uint8List? firstKeyPackage) async {
    final gid = uuidBytes(c.id);
    var keyPackage = firstKeyPackage;
    for (var attempt = 0; attempt < 5; attempt++) {
      await _fetchMissing(c);
      if (c.pendingCommitHash != null && _device != null) {
        try {
          core.convCommitDiscard(_device!, gid);
        } on CoreException {
          // Already discarded or confirmed.
        }
        c.pendingCommitHash = null;
        await _saveDeviceAndConvs();
      }
      keyPackage ??= await api.takeDeviceKeyPackage(p.link.id);
      if (!listEquals(core.keyPackageSigner(keyPackage), p.signer)) {
        throw ApiException(0, "The new device's keys changed while approving it. Nothing was approved; start again.");
      }
      final staged = core.convAddMembersStaged(_device!, gid, [keyPackage]);
      c.pendingCommitHash = _commitHash(staged.commit);
      await _saveDeviceAndConvs();
      try {
        final seq = await api.addDevices(c.id,
            commit: staged.commit, welcome: staged.welcome, recipients: [p.link.id], baseSeq: c.lastSeq);
        core.convCommitConfirm(_device!, gid);
        c.pendingCommitHash = null;
        c.sentSeqs.add(seq); // our own commit: never decrypted again
        _advanceOwn(c);
        await _saveDeviceAndConvs();
        if (calls.session != null) callsOnStateChanged();
        return;
      } on ApiException catch (e) {
        if (e.status >= 400 && e.status < 500) {
          if (_device != null) {
            try {
              core.convCommitDiscard(_device!, gid);
            } on CoreException {
              // Already discarded or group no longer present.
            }
          }
          c.pendingCommitHash = null;
          await _saveDeviceAndConvs();
        }
        if (e.status == 409 && e.message.contains('already')) return;
        if (e.status == 409 && e.message.contains('changed')) continue;
        rethrow;
      }
    }
    throw ApiException(409, 'The chat with ${c.peer} kept changing. Try approving again.');
  }

  /// The person decided not to let a device in.
  Future<void> rejectLink(PendingLink l) async {
    await api.revokeDevice(l.id);
    pendingLinks = pendingLinks.where((x) => x.id != l.id).toList();
    notifyListeners();
  }

  /// Remove one of this account's devices. It is signed out and gets nothing more from the
  /// server. (It stays a member of existing encryption groups until another member removes it.)
  Future<void> removeDevice(String id) async {
    await api.revokeDevice(id);
    if (id == _deviceId) await _handleRevoked();
    notifyListeners();
  }

  /// This device was removed: delete its local data and sign out.
  Future<void> _handleRevoked() async {
    final name = username;
    await pushOnSignOut();
    await _teardownSession();
    if (name != null) await _wipeLocal(name);
    await device.setActiveUser(null);
    notice = 'This device was removed from your account.';
    api.token = null;
    username = null;
    phase = Phase.signedOut;
    _notifyStateChange();
  }
}
