// Settings: the synced copy (sealed under the history key), its local cache, per-chat overrides,
// privacy, account deletion, export and local history. Part of [YapApp] (see app_state.dart).
//
// How the synced copy stays right: every change is applied at once and remembered as a set of
// "dirty" keys (the keys of [AppSettings.toJson] that changed here and that the server has not
// accepted yet). A write carries the version this device last saw. If another device wrote first
// (409), the server copy is taken, this device's dirty keys are laid over it, and the write is
// retried once. Dirty keys are persisted, so a change made offline survives a restart.

part of 'app_state.dart';

const _settingsContext = 'settings:v1';

/// Sync bookkeeping for the synced settings copy. Lives on [YapApp] (see app_state.dart).
class _SettingsSync {
  /// Keys of [AppSettings.toJson] changed on this device and not yet accepted by the server.
  final Set<String> dirty = {};

  /// Settings network work runs one job at a time, and never inside the message queue.
  Future<void> queue = Future<void>.value();

  void reset() {
    dirty.clear();
    queue = Future<void>.value();
  }
}

extension YapAppSettings on YapApp {
  // ------------------------------------------------------------ local copy

  /// Load the cached settings of [name] (sealed with the local key), then move a link-preview flag
  /// from the old per-device preference into them. Runs once: the old key is deleted.
  Future<void> _loadSettingsLocal(String name) async {
    final sealed = await store.getBytes('settings.$name');
    final key = _localKey;
    settings = AppSettings();
    _sync.dirty.clear();
    if (sealed != null && key != null) {
      try {
        final opened = await core.vaultOpenAsync(key, 'settings:$name', sealed);
        final j = jsonDecode(utf8.decode(opened)) as Map<String, dynamic>;
        settings = AppSettings.fromJson((j['s'] as Map<String, dynamic>?) ?? const {}, version: (j['v'] as int?) ?? 0);
        _sync.dirty.addAll(((j['d'] as List?) ?? const []).whereType<String>());
      } catch (_) {
        // Unreadable cache: start from the defaults. The server copy is fetched on the next refresh.
      }
    }
    await _takeLegacyAutoLoad();
    final old = await store.getString('prefs.linkPreviews.$name');
    if (old != null) {
      if (sealed == null) {
        settings.linkPreviews = old == '1';
        _sync.dirty.add('previews');
      }
      await store.delete('prefs.linkPreviews.$name');
      await _saveSettingsLocal();
    }
  }

  Future<void> _saveSettingsLocal() async {
    final name = username;
    final key = _localKey;
    if (name == null || key == null) return;
    final body = jsonEncode({'v': settings.version, 'd': _sync.dirty.toList(), 's': settings.toJson()});
    final sealed = await core.vaultSealAsync(key, 'settings:$name', Uint8List.fromList(utf8.encode(body)));
    await store.putBytes('settings.$name', sealed);
  }

  // ------------------------------------------------------ changing settings

  /// Apply [change] at once (the UI updates now), keep it on this device, and send it to the
  /// server copy. Never throws for a network problem: the change stays marked and goes out with
  /// the next change or the next reconnect.
  Future<void> updateSettings(void Function(AppSettings) change) async {
    final before = settings.toJson();
    final muteBefore = pushMuteMap();
    final next = settings.copy();
    change(next);
    final after = next.toJson();
    _markDirty(before, after);
    settings = next;
    if (!mapEquals(muteBefore, pushMuteMap())) _pushMuteChanges.add(null);
    notifyListeners();
    await _saveSettingsLocal();
    await _runSettingsJob(() => _pushOnce());
  }

  /// Dirty keys: every top-level key that changed, and for the chat map each chat that changed
  /// (`chats/<id>`), so two devices that change different chats do not overwrite each other.
  void _markDirty(Map<String, dynamic> before, Map<String, dynamic> after) {
    for (final k in {...before.keys, ...after.keys}) {
      if (k == 'chats') continue;
      if (jsonEncode(before[k]) != jsonEncode(after[k])) _sync.dirty.add(k);
    }
    final b = _chatMap(before), a = _chatMap(after);
    for (final id in {...b.keys, ...a.keys}) {
      if (jsonEncode(b[id]) != jsonEncode(a[id])) _sync.dirty.add('chats/$id');
    }
  }

  static Map<String, dynamic> _chatMap(Map<String, dynamic> j) =>
      j['chats'] is Map ? Map<String, dynamic>.from(j['chats'] as Map) : <String, dynamic>{};

  /// True when a dirty key's value is the same in [sent] (what the server now has) and [now].
  bool _settled(String key, Map<String, dynamic> sent, Map<String, dynamic> now) {
    if (key.startsWith('chats/')) {
      final id = key.substring(6);
      return jsonEncode(_chatMap(sent)[id]) == jsonEncode(_chatMap(now)[id]);
    }
    return jsonEncode(sent[key]) == jsonEncode(now[key]);
  }

  Future<void> _runSettingsJob(Future<void> Function() job) {
    final done = _sync.queue.then((_) => job()).catchError((Object _) {});
    _sync.queue = done;
    return done;
  }

  /// Send the settings if anything is marked dirty. Only runs on an approved device with the
  /// history key (the copy is sealed under it).
  Future<void> _pushOnce({bool retried = false}) async {
    final key = _histKey;
    if (key == null || username == null || _deviceState != DeviceState.approved || _sync.dirty.isEmpty) return;
    final sent = settings.toJson();
    final sealed = await core.vaultSealAsync(key, _settingsContext, Uint8List.fromList(utf8.encode(jsonEncode(sent))));
    final SettingsWrite result;
    try {
      result = await api.putSettings(version: settings.version, data: sealed);
    } on ApiException {
      return; // offline, or refused for now (rate limit): the change stays marked
    }
    switch (result) {
      case SettingsSaved(:final version):
        final now = settings.toJson();
        // A key changed again while the write was in flight stays dirty.
        _sync.dirty.removeWhere((k) => _settled(k, sent, now));
        settings.version = version;
        await _saveSettingsLocal();
      case SettingsConflict(:final version, :final data):
        _adoptRemote(version, data == null ? null : _openSettings(key, data));
        await _saveSettingsLocal();
        notifyListeners();
        if (!retried && _sync.dirty.isNotEmpty) await _pushOnce(retried: true);
    }
  }

  /// The automatic download rules used to be synced. They are device-local now: an old copy's
  /// values are taken over once (see DeviceSettings.importLegacyAutoLoad).
  Future<void> _takeLegacyAutoLoad() async {
    final old = settings.legacyAutoLoad;
    if (old == null) return;
    await device.importLegacyAutoLoad(images: old.images, videos: old.videos, filesMb: old.filesMb);
  }

  /// Take the server copy at [version], with this device's dirty keys laid over it. An unreadable
  /// server copy ([remote] null) is replaced by this device's copy.
  void _adoptRemote(int version, Map<String, dynamic>? remote) {
    final muteBefore = pushMuteMap();
    final prevAvatar = settings.avatar;
    if (remote == null) {
      final all = settings.toJson();
      _sync.dirty.addAll(all.keys.where((k) => k != 'chats'));
      _sync.dirty.addAll([for (final id in _chatMap(all).keys) 'chats/$id']);
      settings.version = version;
      return;
    }
    final local = settings.toJson();
    final merged = Map<String, dynamic>.of(remote);
    for (final k in _sync.dirty) {
      if (k != 'chats' && !k.startsWith('chats/') && k != 'avatar' && local.containsKey(k)) {
        merged[k] = local[k];
      }
    }
    // Own avatar pointer merges strictly by highest-version-wins so a newer upload or removal
    // tombstone on any device can never be rolled back by an older copy.
    final localAv = AvatarRef.tryFromJson(local['avatar']);
    final remoteAv = AvatarRef.tryFromJson(remote['avatar']);
    final lv = localAv?.version ?? 0;
    final rv = remoteAv?.version ?? 0;
    if (rv > lv) {
      merged['avatar'] = remoteAv!.toJson();
      _sync.dirty.remove('avatar');
    } else if (lv > rv) {
      merged['avatar'] = localAv!.toJson();
      _sync.dirty.add('avatar');
    } else if (remoteAv != null) {
      merged['avatar'] = remoteAv.toJson();
      _sync.dirty.remove('avatar');
    } else {
      merged.remove('avatar');
      _sync.dirty.remove('avatar');
    }
    merged['chats'] = _mergeChats(_chatMap(local), _chatMap(remote));
    if ((merged['chats'] as Map).isEmpty) merged.remove('chats');
    settings = AppSettings.fromJson(merged, version: version);
    if (!mapEquals(muteBefore, pushMuteMap())) _pushMuteChanges.add(null);
    if (settings.avatar != prevAvatar) _onOwnAvatarPointerUpdated(settings.avatar);
    unawaited(_takeLegacyAutoLoad());
    unawaited(_enforceDeleted());
  }

  /// The chat map after a remote copy arrived: chats this device changed (dirty) keep its state,
  /// the others take the remote state. A delete marker never goes backwards, whichever copy has it.
  Map<String, dynamic> _mergeChats(Map<String, dynamic> local, Map<String, dynamic> remote) {
    final out = Map<String, dynamic>.of(remote);
    for (final k in _sync.dirty) {
      if (!k.startsWith('chats/')) continue;
      final id = k.substring(6);
      if (local.containsKey(id)) {
        out[id] = local[id];
      } else {
        out.remove(id);
      }
    }
    int delOf(Object? entry) => entry is Map && entry['del'] is int ? entry['del'] as int : 0;
    for (final id in {...local.keys, ...remote.keys}) {
      final del = [delOf(local[id]), delOf(remote[id])].reduce((a, b) => a > b ? a : b);
      if (del <= 0) continue;
      final entry = out[id] is Map ? Map<String, dynamic>.from(out[id] as Map) : <String, dynamic>{};
      if (delOf(entry) < del) entry['del'] = del;
      out[id] = entry;
    }
    return out;
  }

  Map<String, dynamic>? _openSettings(Uint8List key, Uint8List sealed) {
    try {
      return jsonDecode(utf8.decode(core.vaultOpen(key, _settingsContext, sealed))) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Fetch the server copy when it is newer, then send anything still dirty. Called on every
  /// refresh (sign-in and each reconnect).
  Future<void> _pullSettings() => _runSettingsJob(_pullOnce);

  Future<void> _pullOnce() async {
    final key = _histKey;
    if (key == null || username == null || _deviceState != DeviceState.approved) return;
    final ({int version, Uint8List? data}) remote;
    try {
      remote = await api.getSettings();
    } on ApiException {
      return;
    }
    if (remote.version > settings.version) {
      _adoptRemote(remote.version, remote.data == null ? null : _openSettings(key, remote.data!));
      await _saveSettingsLocal();
      notifyListeners();
    }
    if (_sync.dirty.isNotEmpty) await _pushOnce();
  }

  // ---------------------------------------------------- per-chat overrides

  /// Change this chat's overrides. They stay on this device (they are not synced).
  Future<void> updateChatSettings(Conversation c, void Function(ChatSettings) change) async {
    change(c.chat);
    notifyListeners();
    await _saveConvs();
  }

  // -------------------------------------------------------------- privacy

  /// Who may start a chat with me, and who may add me to a group. Enforced by the server.
  Future<({Audience requests, Audience groups})> loadPrivacy() async {
    final p = await api.getPrivacy();
    return (requests: _audience(p.allowRequests), groups: _audience(p.allowGroups));
  }

  Future<void> setPrivacy(Audience requests, Audience groups) =>
      api.putPrivacy(allowRequests: requests.name, allowGroups: groups.name);

  Audience _audience(String v) => v == 'nobody' ? Audience.nobody : Audience.everyone;

  // ------------------------------------------------------- account deletion

  /// Delete the account on the server, then everything this device holds for it. [typedUsername]
  /// must be the account's own name (the server checks it again).
  Future<void> deleteAccount(String typedUsername) async {
    final name = username;
    if (name == null) throw ApiException(401, 'You are not signed in');
    await api.deleteAccount(typedUsername.trim());
    try {
      await push.registrar.unsubscribe();
    } catch (_) {}
    try {
      await api.deleteVoipPush();
    } on ApiException {
      // Account is already deleted on the server (cascading VoIP rows).
    }
    await device.setPushOnHere(false);
    await device.clearPushForUser(name);
    await device.removePin();
    await _teardownSession();
    await _wipeLocal(name);
    await store.deleteSecret('session.$name');
    await store.deleteSecretKey('local.$name');
    if (await store.getString('last_user') == name) await store.delete('last_user');
    await device.setActiveUser(null);
    _localKey = null;
    _blobCache.clear();
    _blobCacheBytes = 0;
    blockedUsernames = <String>{};
    api.token = null;
    username = null;
    notice = SettingsStrings.accountDeletedNotice;
    phase = Phase.signedOut;
    _notifyStateChange();
  }

  // -------------------------------------------------------------- export

  /// A JSON document with the chats this device holds: text, times, senders, and the names and
  /// sizes of files (never the file contents). The UI saves it.
  Future<String> exportData() async {
    final me = username;
    for (final c in _convs.values.toList()) {
      if (!c.messagesLoaded) await ensureMessagesLoaded(c.id);
    }
    final chats = [
      for (final c in conversations)
        {
          'with': c.peer,
          'state': c.state.name,
          'messages': [
            for (final m in c.messages)
              {
                'time': m.time.toUtc().toIso8601String(),
                'from': m.mine ? me : (m.sender.isNotEmpty ? m.sender : c.peer),
                'text': m.text,
                if (m.attachments.isNotEmpty)
                  'files': [
                    for (final a in m.attachments) {'name': a.name, 'type': a.mime, 'size': a.size},
                  ],
                if (m.previews.isNotEmpty) 'links': [for (final p in m.previews) p.url],
              },
          ],
        },
    ];
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'yappitron-export',
      'format_version': 1,
      'account': me,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'note': SettingsStrings.exportNote,
      'chats': chats,
    });
  }

  // ----------------------------------------------------------- local history

  /// Remove the messages of [c] from this device. Other devices and the encrypted history
  /// backup keep their copies.
  Future<void> clearLocalHistory(Conversation c) async {
    await _clearOneAndWipe(c);
    await _saveConvs();
    notifyListeners();
  }

  Future<void> clearAllLocalHistory() async {
    for (final c in _convs.values.toList()) {
      await _clearOneAndWipe(c);
    }
    await _saveConvs();
    notifyListeners();
  }

  Future<void> _clearOneAndWipe(Conversation c) async {
    final inflight = _loadingMessages[c.id];
    if (inflight != null) {
      await inflight;
    }
    _clearOne(c);
    c.messagesLoaded = true;
    final pagesToDelete = Set<int>.of(c.messagePages);
    c.messagePages.clear();
    c.dirtyPages.clear();
    c.hasLegacyMessagesBlob = false;
    _dirtyMsgConvs.remove(c.id);
    final name = username;
    if (name != null) {
      await _deleteMessagesFor(name, c.id, pages: pagesToDelete);
    }
  }

  void _clearOne(Conversation c) {
    c.clearMessages();
    // The archive held these messages for this chat; it must not bring them back.
    c.archiveSeq = c.archiveUntil;
  }
}
