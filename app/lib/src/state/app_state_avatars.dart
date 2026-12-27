// End-to-end encrypted profile avatars: local cache (bounded LRU memory + encrypted disk vault),
// upload/removal, lazy fetch & decrypt, and eligible-chat pointer broadcast (`ctl: 'avatar'`).
// Part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

const _maxAvatarCacheEntries = 64;
const _maxAvatarCacheBytes = 4 * 1024 * 1024;
const _maxAvatarDiskEntries = 64;
const _maxDecryptedAvatarBytes = 256 * 1024;
const _avatarVersionWaitBackoff = Duration(seconds: 15);
const _avatarErrorBackoff = Duration(seconds: 60);

Uint8List _packAvatarDiskPayload(int version, Uint8List imageBytes) {
  final out = Uint8List(8 + imageBytes.length);
  final bd = ByteData.sublistView(out, 0, 8);
  // Split 64-bit integer into two 32-bit big-endian words so Web (dart2js) is fully supported.
  final hi = version ~/ 0x100000000;
  final lo = version & 0xFFFFFFFF;
  bd.setUint32(0, hi, Endian.big);
  bd.setUint32(4, lo, Endian.big);
  out.setRange(8, out.length, imageBytes);
  return out;
}

({int version, Uint8List bytes})? _unpackAvatarDiskPayload(Uint8List raw) {
  if (raw.length <= 8) return null;
  final bd = ByteData.sublistView(raw, 0, 8);
  final hi = bd.getUint32(0, Endian.big);
  final lo = bd.getUint32(4, Endian.big);
  final version = hi * 0x100000000 + lo;
  if (version <= 0) return null;
  return (version: version, bytes: Uint8List.sublistView(raw, 8));
}

extension YapAppAvatars on YapApp {
  String _canonAvatarUser(String name) => name.trim().toLowerCase();

  AvatarRef? _currentAvatarPointer(String canonUser) {
    final me = username != null ? _canonAvatarUser(username!) : null;
    if (me != null && canonUser == me) return settings.avatar;
    return _avatarIndex[canonUser];
  }

  /// Synchronously peeks at the decrypted avatar bytes for [name]. On a cache miss when a
  /// non-removed pointer is known, schedules a background load (disk vault first, then network)
  /// and notifies [avatarChanges] once ready. Returns null for empty names or blocked peers.
  Uint8List? avatarBytesFor(String name) {
    final user = _canonAvatarUser(name);
    if (user.isEmpty) return null;
    final me = username != null ? _canonAvatarUser(username!) : null;
    final isSelf = me != null && user == me;
    if (!isSelf && isBlocked(user)) return null;

    final ptr = isSelf ? settings.avatar : _avatarIndex[user];
    if (ptr == null || ptr.isRemoved) {
      _cacheAvatarEvict(user);
      return null;
    }

    final hit = _cacheAvatarGet(user);
    if (hit != null) return hit;

    if (_avatarLoading.containsKey(user)) return null;
    final backoff = _avatarBackoffUntil[user];
    if (backoff != null && _now().isBefore(backoff)) return null;

    final future = _loadAvatar(user, ptr);
    _avatarLoading[user] = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_avatarLoading[user], future)) {
          _avatarLoading.remove(user);
        }
      }),
    );
    return null;
  }

  /// Encodes, encrypts under a fresh 32-byte key, uploads, caches, persists to synced settings,
  /// and shares this account's new avatar pointer to all eligible joined chats.
  Future<void> setOwnAvatar(Uint8List rawBytes) async {
    if (_multiTabConflict) {
      throw ApiException(0, 'Yappitron is active in another tab. Tap "Use here" to continue in this tab.');
    }
    final sessionUser = username;
    if (sessionUser == null || _deviceState != DeviceState.approved) {
      throw ApiException(401, 'You must be signed in on an approved device to update your profile photo.');
    }

    final encoded = await encodeAvatarImage(rawBytes);
    final key = randomBytes(32);
    final sealed = await core.blobSealAsync(key, encoded);
    final version = await api.putAvatar(sealed);
    if (_disposed || username != sessionUser) return;
    if ((settings.avatar?.version ?? 0) >= version) return;

    final canonMe = _canonAvatarUser(sessionUser);
    final ref = AvatarRef(version: version, key: key);
    _cacheAvatarPut(canonMe, encoded);
    _avatarBackoffUntil.remove(canonMe);
    _avatarLoading.remove(canonMe);
    await _saveAvatarDisk(sessionUser, canonMe, version, encoded);
    if (_disposed || username != sessionUser) return;
    if ((settings.avatar?.version ?? 0) >= version) {
      _cacheAvatarEvict(canonMe);
      return;
    }
    await updateSettings((s) {
      if ((s.avatar?.version ?? 0) < ref.version) s.avatar = ref;
    });
    if (_disposed || username != sessionUser) return;
    _notifyAvatarChanges();
    unawaited(_shareOwnAvatarToEligibleChats());
  }

  /// Removes this account's encrypted avatar from the server, records a monotonic removal
  /// tombstone in synced settings, clears local caches, and notifies eligible joined chats.
  Future<void> removeOwnAvatar() async {
    if (_multiTabConflict) {
      throw ApiException(0, 'Yappitron is active in another tab. Tap "Use here" to continue in this tab.');
    }
    final sessionUser = username;
    if (sessionUser == null || _deviceState != DeviceState.approved) {
      throw ApiException(401, 'You must be signed in on an approved device to remove your profile photo.');
    }

    final serverV = await api.deleteAvatar();
    if (_disposed || username != sessionUser) return;

    final canonMe = _canonAvatarUser(sessionUser);
    if (serverV <= 0) {
      _cacheAvatarEvict(canonMe);
      _avatarBackoffUntil.remove(canonMe);
      _avatarLoading.remove(canonMe);
      await _deleteAvatarDisk(sessionUser, canonMe);
      if (_disposed || username != sessionUser) return;
      if (settings.avatar != null) {
        await updateSettings((s) => s.avatar = null);
      }
      if (_disposed || username != sessionUser) return;
      _notifyAvatarChanges();
      return;
    }

    if ((settings.avatar?.version ?? 0) > serverV) return;

    final ref = AvatarRef(version: serverV, key: null);
    _cacheAvatarEvict(canonMe);
    _avatarBackoffUntil.remove(canonMe);
    _avatarLoading.remove(canonMe);
    await _deleteAvatarDisk(sessionUser, canonMe);
    if (_disposed || username != sessionUser) return;
    await updateSettings((s) {
      final cur = s.avatar;
      if (cur == null || serverV > cur.version || (serverV == cur.version && !cur.isRemoved)) {
        s.avatar = ref;
      }
    });
    if (_disposed || username != sessionUser) return;
    _notifyAvatarChanges();
    unawaited(_shareOwnAvatarToEligibleChats());
  }

  // ------------------------------------------------------------- internal load & cache

  Future<void> _loadAvatar(String user, AvatarRef ptr) async {
    final sessionUser = username;
    final localKey = _localKey;
    final key = ptr.key;
    if (_disposed || sessionUser == null || key == null) return;
    final isSelf = user == _canonAvatarUser(sessionUser);
    if (!isSelf && isBlocked(user)) return;

    // 1. Check encrypted disk vault first (0 network calls on reload when version matches).
    if (localKey != null) {
      try {
        final sealedDisk = await store.getBytes('avatar_img.$sessionUser.$user');
        if (_disposed || username != sessionUser || (!isSelf && isBlocked(user))) return;
        if (_currentAvatarPointer(user) != ptr) return;
        if (sealedDisk != null) {
          final opened = await core.vaultOpenAsync(localKey, 'avatar_img:$sessionUser:$user', sealedDisk);
          final unpacked = _unpackAvatarDiskPayload(opened);
          if (unpacked != null &&
              unpacked.version == ptr.version &&
              unpacked.bytes.isNotEmpty &&
              unpacked.bytes.length <= _maxDecryptedAvatarBytes &&
              isValidAvatarMagic(unpacked.bytes)) {
            if (_disposed || username != sessionUser || (!isSelf && isBlocked(user))) return;
            if (_currentAvatarPointer(user) != ptr) return;
            _cacheAvatarPut(user, unpacked.bytes);
            _avatarBackoffUntil.remove(user);
            _notifyAvatarChanges();
            return;
          }
        }
      } catch (_) {
        // Corrupt or unreadable disk entry: fall through to network fetch.
      }
    }

    if (_disposed || username != sessionUser || (!isSelf && isBlocked(user))) return;
    if (_currentAvatarPointer(user) != ptr) return;

    // 2. Download ciphertext from the server.
    final AvatarDownload dl;
    try {
      dl = await api.downloadAvatar(user);
    } on ApiException {
      _avatarBackoffUntil[user] = _now().add(_avatarErrorBackoff);
      return;
    }

    if (_disposed || username != sessionUser || (!isSelf && isBlocked(user))) return;
    if (_currentAvatarPointer(user) != ptr) return;

    switch (dl) {
      case AvatarNotFound():
        _avatarBackoffUntil[user] = _now().add(_avatarErrorBackoff);
        return;
      case AvatarNotModified():
        _avatarBackoffUntil[user] = _now().add(_avatarVersionWaitBackoff);
        return;
      case AvatarDownloaded(:final version, :final bytes):
        if (version != ptr.version) {
          // Server already holds a newer (or mismatched) version than the pointer we know:
          // wait briefly for the newer ctl: 'avatar' message instead of hammering the server.
          _avatarBackoffUntil[user] = _now().add(_avatarVersionWaitBackoff);
          return;
        }
        final Uint8List plain;
        try {
          plain = await core.blobOpenAsync(key, bytes);
        } on CoreException {
          _avatarBackoffUntil[user] = _now().add(_avatarErrorBackoff);
          return;
        }
        if (plain.isEmpty || plain.length > _maxDecryptedAvatarBytes || !isValidAvatarMagic(plain)) {
          _avatarBackoffUntil[user] = _now().add(_avatarErrorBackoff);
          return;
        }
        if (_disposed || username != sessionUser || (!isSelf && isBlocked(user))) return;
        if (_currentAvatarPointer(user) != ptr) return;

        _cacheAvatarPut(user, plain);
        _avatarBackoffUntil.remove(user);
        await _saveAvatarDisk(sessionUser, user, ptr.version, plain);
        if (_disposed || username != sessionUser || (!isSelf && isBlocked(user))) return;
        _notifyAvatarChanges();
    }
  }

  Uint8List? _cacheAvatarGet(String user) {
    final hit = _avatarCache.remove(user);
    if (hit != null) {
      _avatarCache[user] = hit; // promote to MRU
    }
    return hit;
  }

  void _cacheAvatarPut(String user, Uint8List bytes) {
    final prev = _avatarCache.remove(user);
    if (prev != null) _avatarCacheBytes -= prev.length;
    _avatarCache[user] = bytes;
    _avatarCacheBytes += bytes.length;
    while (_avatarCache.length > _maxAvatarCacheEntries ||
        (_avatarCacheBytes > _maxAvatarCacheBytes && _avatarCache.length > 1)) {
      final oldest = _avatarCache.keys.first;
      final removed = _avatarCache.remove(oldest);
      if (removed != null) _avatarCacheBytes -= removed.length;
    }
  }

  void _cacheAvatarEvict(String user) {
    final removed = _avatarCache.remove(user);
    if (removed != null) _avatarCacheBytes -= removed.length;
  }

  void _notifyAvatarChanges() {
    if (!_disposed) _avatarChanges.notify();
  }

  // ------------------------------------------------------------- control & sync hooks

  /// Handles an authenticated `ctl: 'avatar'` control message. ALWAYS keys by the MLS-authenticated
  /// [sender] (never trusts any username field inside [data]). Highest version wins.
  void _onAvatarControl(String sender, Map<String, dynamic> data) {
    final user = _canonAvatarUser(sender);
    if (user.isEmpty) return;
    final incoming = AvatarRef.tryFromJson(data);
    if (incoming == null) return;

    final me = username != null ? _canonAvatarUser(username!) : null;
    if (me != null && user == me) {
      // Own avatar pointer is governed by synced settings (`settings.avatar`).
      return;
    }

    final current = _avatarIndex[user];
    if (current != null && incoming.version <= current.version) return;

    _avatarIndex[user] = incoming;
    _avatarBackoffUntil.remove(user);
    _avatarLoading.remove(user);
    _cacheAvatarEvict(user);

    final sessionUser = username;
    if (incoming.isRemoved && sessionUser != null) {
      unawaited(_deleteAvatarDisk(sessionUser, user));
    } else {
      unawaited(_saveAvatarIndex());
    }
    if (!isBlocked(user)) {
      _notifyAvatarChanges();
    }
  }

  /// Called when remote settings sync updates `settings.avatar`.
  void _onOwnAvatarPointerUpdated(AvatarRef? next) {
    final me = username;
    if (me == null) return;
    final canonMe = _canonAvatarUser(me);
    _cacheAvatarEvict(canonMe);
    _avatarBackoffUntil.remove(canonMe);
    _avatarLoading.remove(canonMe);
    if (next == null || next.isRemoved) {
      unawaited(_deleteAvatarDisk(me, canonMe));
    }
    _notifyAvatarChanges();
    if (next != null) {
      unawaited(_shareOwnAvatarToEligibleChats());
    }
  }

  void _onUserBlockedAvatar(String canonUser) {
    _cacheAvatarEvict(canonUser);
    _avatarBackoffUntil.remove(canonUser);
    _avatarLoading.remove(canonUser);
    _notifyAvatarChanges();
  }

  void _onUserUnblockedAvatar(String canonUser) {
    _avatarBackoffUntil.remove(canonUser);
    _notifyAvatarChanges();
  }

  // ------------------------------------------------------------- eligible-chat broadcast

  bool _hasOtherJoinedMember(Conversation c) {
    final me = username;
    return c.members.any((m) => m.username != me && m.state == 'joined');
  }

  bool _isAvatarShareEligible(Conversation c) =>
      c.state == ConversationState.joined && !c.stale && _hasOtherJoinedMember(c);

  Future<void> _shareOwnAvatarToEligibleChats() async {
    if (_disposed || _multiTabConflict || _device == null || _deviceState != DeviceState.approved) return;
    final myRef = settings.avatar;
    if (myRef == null) return;
    for (final c in _convs.values.toList()) {
      if (_disposed || settings.avatar != myRef) return;
      if (!_isAvatarShareEligible(c)) continue;
      if (c.sharedAvatarVersion >= myRef.version) continue;
      await _shareOwnAvatarTo(c);
    }
  }

  Future<void> _shareOwnAvatarTo(Conversation c, {bool force = false}) async {
    if (_disposed || _multiTabConflict || _device == null || _deviceState != DeviceState.approved) return;
    final myRef = settings.avatar;
    if (myRef == null) return;
    final shouldForce = force && !myRef.isRemoved;
    if (!_isAvatarShareEligible(c)) return;
    if (!shouldForce && c.sharedAvatarVersion >= myRef.version) return;
    try {
      await _send(c, ctl: 'avatar', data: myRef.toJson(), deferPersistence: true);
      if (c.sharedAvatarVersion < myRef.version) {
        c.sharedAvatarVersion = myRef.version;
        _scheduleSave(convs: true);
      }
    } catch (_) {
      // Best-effort; retried on the next _refresh().
    }
  }

  // ------------------------------------------------------------- disk vault lifecycle

  Future<void> _loadAvatarIndex(String name) async {
    _clearAvatarMemoryState();
    final key = _localKey;
    if (key == null) return;
    final sealed = await store.getBytes('avatars.$name');
    if (sealed == null) return;
    try {
      final opened = await core.vaultOpenAsync(key, 'avatars:$name', sealed);
      final j = jsonDecode(utf8.decode(opened));
      if (j is! Map) return;
      final index = j['index'];
      if (index is Map) {
        for (final e in index.entries) {
          if (e.key is! String) continue;
          final canon = _canonAvatarUser(e.key as String);
          final ref = AvatarRef.tryFromJson(e.value);
          if (canon.isNotEmpty && ref != null) {
            _avatarIndex[canon] = ref;
          }
        }
      }
      final order = j['order'];
      if (order is List) {
        for (final item in order) {
          if (item is String && item.isNotEmpty && !_avatarDiskOrder.contains(item)) {
            _avatarDiskOrder.add(item);
          }
        }
        while (_avatarDiskOrder.length > _maxAvatarDiskEntries) {
          _avatarDiskOrder.removeAt(0);
        }
      }
    } catch (_) {
      // Unreadable avatar index: start fresh; peers' pointers repopulate from log/archive.
      _avatarIndex.clear();
      _avatarDiskOrder.clear();
    }
  }

  Future<void> _saveAvatarIndex() {
    final sessionUser = username;
    final key = _localKey;
    if (sessionUser == null || key == null) return Future.value();
    _avatarIndexSaveChain = _avatarIndexSaveChain.then((_) async {
      if (_disposed || username != sessionUser || _localKey == null) return;
      final payload = jsonEncode({
        'index': {for (final e in _avatarIndex.entries) e.key: e.value.toJson()},
        'order': List<String>.of(_avatarDiskOrder),
      });
      final sealed = await core.vaultSealAsync(
        _localKey!,
        'avatars:$sessionUser',
        Uint8List.fromList(utf8.encode(payload)),
      );
      if (_disposed || username != sessionUser) return;
      await store.putBytes('avatars.$sessionUser', sealed);
    }).catchError((Object _) {});
    return _avatarIndexSaveChain;
  }

  Future<void> _saveAvatarDisk(String sessionUser, String target, int version, Uint8List imageBytes) async {
    final key = _localKey;
    if (_disposed || key == null || username != sessionUser) return;
    try {
      final packed = _packAvatarDiskPayload(version, imageBytes);
      final sealed = await core.vaultSealAsync(key, 'avatar_img:$sessionUser:$target', packed);
      if (_disposed || username != sessionUser) return;
      await store.putBytes('avatar_img.$sessionUser.$target', sealed);
      if (_disposed || username != sessionUser) return;
      _avatarDiskOrder.remove(target);
      _avatarDiskOrder.add(target);
      while (_avatarDiskOrder.length > _maxAvatarDiskEntries) {
        if (_disposed || username != sessionUser) return;
        final evicted = _avatarDiskOrder.removeAt(0);
        await store.delete('avatar_img.$sessionUser.$evicted');
        if (_disposed || username != sessionUser) return;
      }
      if (_disposed || username != sessionUser) return;
      await _saveAvatarIndex();
      if (_disposed || username != sessionUser) return;
    } catch (_) {
      // Non-fatal: memory cache still serves this session.
    }
  }

  Future<void> _deleteAvatarDisk(String sessionUser, String target) async {
    if (_disposed || username != sessionUser) return;
    _avatarDiskOrder.remove(target);
    try {
      if (_disposed || username != sessionUser) return;
      await store.delete('avatar_img.$sessionUser.$target');
      if (_disposed || username != sessionUser) return;
      await _saveAvatarIndex();
      if (_disposed || username != sessionUser) return;
    } catch (_) {}
  }

  void _clearAvatarMemoryState() {
    _avatarIndex.clear();
    _avatarCache.clear();
    _avatarCacheBytes = 0;
    _avatarLoading.clear();
    _avatarBackoffUntil.clear();
    _avatarDiskOrder.clear();
    _avatarIndexSaveChain = Future.value();
  }

  Future<void> _wipeAvatarsLocal(String name) async {
    final targets = <String>{
      _canonAvatarUser(name),
      ..._avatarDiskOrder,
      ..._avatarIndex.keys,
    };
    final key = _localKey;
    final sealed = await store.getBytes('avatars.$name');
    if (sealed != null && key != null) {
      try {
        final opened = await core.vaultOpenAsync(key, 'avatars:$name', sealed);
        final j = jsonDecode(utf8.decode(opened));
        if (j is Map) {
          final order = j['order'];
          if (order is List) {
            for (final item in order) {
              if (item is String && item.isNotEmpty) targets.add(item);
            }
          }
          final index = j['index'];
          if (index is Map) {
            for (final k in index.keys) {
              if (k is String && k.isNotEmpty) targets.add(_canonAvatarUser(k));
            }
          }
        }
      } catch (_) {}
    }
    for (final target in targets) {
      if (target.isNotEmpty) {
        await store.delete('avatar_img.$name.$target');
      }
    }
    await store.delete('avatars.$name');
    _clearAvatarMemoryState();
  }

  /// Tests only: number of decrypted avatars held in the in-memory LRU cache.
  @visibleForTesting
  int get debugAvatarCacheCount => _avatarCache.length;

  /// Tests only: total bytes held in the in-memory avatar LRU cache.
  @visibleForTesting
  int get debugAvatarCacheBytes => _avatarCacheBytes;

  /// Tests only: current avatar pointer known for [name].
  @visibleForTesting
  AvatarRef? debugAvatarPointerFor(String name) => _currentAvatarPointer(_canonAvatarUser(name));

  /// Tests only: trigger eligible-chat avatar broadcast directly.
  @visibleForTesting
  Future<void> debugShareOwnAvatarToEligibleChats() => _shareOwnAvatarToEligibleChats();
}
