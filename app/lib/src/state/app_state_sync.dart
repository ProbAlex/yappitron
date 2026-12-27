// Local persistence, the realtime connection and the encrypted log: part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

/// How many conversations are hydrated eagerly during `_loadLocal`; larger chat lists load the
/// rest on demand (`ensureMessagesLoaded`) and via yielded background prefetch.
const _eagerHydrateLimit = 8;

/// How many entries `_fetchMissing` processes before yielding to the event loop so UI frames
/// stay responsive during large catch-ups.
const _batchYieldStride = 25;

/// Tracks whether [pushOnSignedIn] has been triggered for the active session of each [YapApp].
/// Kept outside [YapApp] so offline-booted sessions initialize push on their first reconnect.
final _pushSessionInit = Expando<bool>('pushSessionInit');

DateTime? _parseSafeTimestamp(Object? raw) {
  if (raw is! int) return null;
  if (raw < -8640000000000000 || raw > 8640000000000000) return null;
  try {
    return DateTime.fromMillisecondsSinceEpoch(raw);
  } on ArgumentError {
    return null;
  }
}

class _EntryOutcome {
  bool messagesChanged = false;
  bool mlsChanged = false;
  bool callChanged = false;
  bool typingChanged = false;
  bool advanced = false;
  bool decryptFailed = false;
}

extension YapAppSync on YapApp {
  // --------------------------------------------------- local persistence

  String _commitHash(Uint8List commit) =>
      base64.encode(core.deriveKey(commit, 'pending-commit'));

  Future<void> _saveDevice() async {
    await store.putBytes('device.$username', core.deviceExport(_device!, _localKey!));
  }

  Future<Uint8List> _sealConvsBlob(String name, Uint8List key) {
    final meta = jsonEncode([for (final c in _convs.values) c.metaJson()]);
    return core.vaultSealAsync(key, 'convs:$name', Uint8List.fromList(utf8.encode(meta)));
  }

  /// Atomically persists MLS device state and conversation metadata in a single batch.
  Future<void> _saveDeviceAndConvs() async {
    final name = username;
    final key = _localKey;
    final dev = _device;
    if (name == null || key == null || dev == null) return;
    final devBlob = core.deviceExport(dev, key);
    final convsBlob = await _sealConvsBlob(name, key);
    await store.putBytesBatch({
      'device.$name': devBlob,
      'convs.$name': convsBlob,
    });
  }

  Future<void> _saveConvs() async {
    final name = username;
    final key = _localKey;
    if (name == null || key == null) return;
    final sealed = await _sealConvsBlob(name, key);
    await store.putBytes('convs.$name', sealed);
  }

  Future<({Map<String, Uint8List> puts, List<String> deletes, Set<int> savedPages, bool clearedLegacy})>
      _prepareDirtyMessagePages(Conversation c, String name, Uint8List key) async {
    if (!c.messagesLoaded) {
      return (puts: const <String, Uint8List>{}, deletes: const <String>[], savedPages: const <int>{}, clearedLegacy: false);
    }
    final dirty = <int>{...c.dirtyPages};
    if (dirty.isEmpty && c.messagePages.isEmpty && c.messages.isNotEmpty) {
      for (final m in c.messages) {
        dirty.add(messagePageOfSeq(m.seq));
      }
    }
    if (dirty.isEmpty && !c.hasLegacyMessagesBlob) {
      return (puts: const <String, Uint8List>{}, deletes: const <String>[], savedPages: const <int>{}, clearedLegacy: false);
    }
    final byPage = <int, List<ChatMessage>>{};
    for (final m in c.messages) {
      final p = messagePageOfSeq(m.seq);
      if (dirty.contains(p)) {
        byPage.putIfAbsent(p, () => []).add(m);
      }
    }
    final puts = <String, Uint8List>{};
    final deletes = <String>[];
    for (final p in dirty) {
      final list = byPage[p];
      final keyName = 'msgs.$name.${c.id}.p$p';
      if (list == null || list.isEmpty) {
        deletes.add(keyName);
        c.messagePages.remove(p);
      } else {
        final json = jsonEncode([for (final m in list) m.toJson()]);
        puts[keyName] = await core.vaultSealAsync(key, 'msgs:$name:${c.id}:p$p', Uint8List.fromList(utf8.encode(json)));
        c.messagePages.add(p);
      }
    }
    var clearedLegacy = false;
    if (c.hasLegacyMessagesBlob) {
      deletes.add('msgs.$name.${c.id}');
      clearedLegacy = true;
    }
    return (puts: puts, deletes: deletes, savedPages: dirty, clearedLegacy: clearedLegacy);
  }

  void _commitDirtyPagesMemory(Conversation c, Set<int> savedPages, bool clearedLegacy) {
    c.dirtyPages.removeAll(savedPages);
    if (clearedLegacy) c.hasLegacyMessagesBlob = false;
  }

  Future<void> _saveMessages(Conversation c) async {
    final name = username;
    final key = _localKey;
    if (name == null || key == null) return;
    if (!c.messagesLoaded) await ensureMessagesLoaded(c.id);
    final prep = await _prepareDirtyMessagePages(c, name, key);
    if (prep.puts.isNotEmpty || prep.deletes.isNotEmpty) {
      final batch = <String, Uint8List>{
        ...prep.puts,
        'convs.$name': await _sealConvsBlob(name, key),
      };
      await store.putBytesBatch(batch);
    }
    _commitDirtyPagesMemory(c, prep.savedPages, prep.clearedLegacy);
    for (final k in prep.deletes) {
      await store.delete(k);
    }
  }

  /// Atomically commits device state, dirty message pages for [c], and conversation metadata.
  Future<void> _saveReceiveBatch(Conversation c, {required bool messagesChanged}) async {
    final name = username;
    final key = _localKey;
    final dev = _device;
    if (name == null || key == null || dev == null) return;
    final batch = <String, Uint8List>{
      'device.$name': core.deviceExport(dev, key),
    };
    var deletes = const <String>[];
    var savedPages = const <int>{};
    var clearedLegacy = false;
    if (messagesChanged && c.messagesLoaded) {
      final prep = await _prepareDirtyMessagePages(c, name, key);
      batch.addAll(prep.puts);
      deletes = prep.deletes;
      savedPages = prep.savedPages;
      clearedLegacy = prep.clearedLegacy;
    }
    batch['convs.$name'] = await _sealConvsBlob(name, key);
    await store.putBytesBatch(batch);
    _commitDirtyPagesMemory(c, savedPages, clearedLegacy);
    for (final k in deletes) {
      await store.delete(k);
    }
  }

  /// Deletes both the legacy single-blob key and all sharded message pages for [convId].
  Future<void> _deleteMessagesFor(String name, String convId, {Iterable<int>? pages}) async {
    await store.delete('msgs.$name.$convId');
    final pageSet = <int>{...?pages, ...?_convs[convId]?.messagePages};
    for (final p in pageSet) {
      await store.delete('msgs.$name.$convId.p$p');
    }
  }

  /// Coalesces non-MLS local vault writes (`convs` and dirty message pages) over a short window so
  /// rapid UI actions (markRead, optimistic sends, reactions) batch into one atomic store write.
  void _scheduleSave({Conversation? conv, bool convs = true}) {
    if (_disposed || username == null || _localKey == null) return;
    if (convs) _convsDirty = true;
    if (conv != null) _dirtyMsgConvs.add(conv.id);
    _persistTimer ??= Timer(const Duration(milliseconds: 50), () {
      _persistTimer = null;
      unawaited(flushPendingSaves().catchError((Object e, StackTrace st) {
        onBackgroundError?.call(e, st);
      }));
    });
  }

  /// Immediately flushes all coalesced non-MLS local saves and waits for any in-flight save to finish.
  Future<void> flushPendingSaves() {
    _persistTimer?.cancel();
    _persistTimer = null;
    _persistChain = _persistChain.then((_) => _flushPendingSavesNow());
    return _persistChain;
  }

  Future<void> _flushPendingSavesNow() async {
    final name = username;
    final key = _localKey;
    final saveConvs = _convsDirty;
    final dirtyConvIds = Set<String>.of(_dirtyMsgConvs);
    _convsDirty = false;
    _dirtyMsgConvs.clear();
    if (name == null || key == null || (!saveConvs && dirtyConvIds.isEmpty)) return;
    final batch = <String, Uint8List>{};
    final deletes = <String>[];
    final committed = <(Conversation, Set<int>, bool)>[];
    for (final id in dirtyConvIds) {
      final c = _convs[id];
      if (c == null || !c.messagesLoaded) continue;
      final prep = await _prepareDirtyMessagePages(c, name, key);
      batch.addAll(prep.puts);
      deletes.addAll(prep.deletes);
      committed.add((c, prep.savedPages, prep.clearedLegacy));
    }
    if (saveConvs || committed.isNotEmpty) {
      batch['convs.$name'] = await _sealConvsBlob(name, key);
    }
    if (batch.isNotEmpty) {
      await store.putBytesBatch(batch);
    }
    for (final (c, pages, legacy) in committed) {
      _commitDirtyPagesMemory(c, pages, legacy);
    }
    for (final k in deletes) {
      await store.delete(k);
    }
  }

  /// Ensures the local encrypted message list for [convId] has been loaded from the vault.
  /// Safe and cheap to call repeatedly (deduplicated while in flight; no-op once loaded).
  Future<void> ensureMessagesLoaded(String convId) {
    final c = _convs[convId];
    if (c == null || c.messagesLoaded) return Future.value();
    final name = username;
    final key = _localKey;
    if (name == null || key == null) {
      c.messagesLoaded = true;
      return Future.value();
    }
    return _loadingMessages.putIfAbsent(convId, () async {
      try {
        await _loadMessagesFor(c, name, key);
        if (!_disposed && identical(_convs[convId], c)) {
          _notifyStateChange(mlsChanged: false);
        }
      } finally {
        _loadingMessages.remove(convId);
      }
    });
  }

  void _ingestStoredMessageList(Conversation c, String name, List<dynamic> msgs) {
    for (final m in msgs) {
      if (m is! Map) continue;
      try {
        final cm = ChatMessage.fromJson(Map<String, dynamic>.from(m));
        // Stored before messages carried their author: our own are ours.
        if (cm.sender.isEmpty && cm.mine) cm.sender = name;
        c.addMessage(cm);
      } catch (_) {
        // Skip any corrupted row without losing the rest of the chat.
      }
    }
  }

  Future<void> _loadMessagesFor(Conversation c, String name, Uint8List key) async {
    if (c.messagesLoaded) return;
    if (c.messagePages.isNotEmpty) {
      final pages = c.messagePages.toList()..sort();
      for (final p in pages) {
        final raw = await store.getBytes('msgs.$name.${c.id}.p$p');
        if (raw == null) continue;
        try {
          final opened = await core.vaultOpenAsync(key, 'msgs:$name:${c.id}:p$p', raw);
          final msgs = jsonDecode(utf8.decode(opened)) as List;
          _ingestStoredMessageList(c, name, msgs);
        } on CoreException {
          // Unreadable shard: leave gap so server/archive can refill.
        } on FormatException {
          // Malformed JSON: skip shard.
        }
      }
      c.dirtyPages.clear();
    } else {
      final raw = await store.getBytes('msgs.$name.${c.id}');
      if (raw != null) {
        c.hasLegacyMessagesBlob = true;
        try {
          final opened = await core.vaultOpenAsync(key, 'msgs:$name:${c.id}', raw);
          final msgs = jsonDecode(utf8.decode(opened)) as List;
          _ingestStoredMessageList(c, name, msgs);
        } on CoreException {
          // Unreadable messages blob: leave empty so server/archive can refill.
        } on FormatException {
          // Malformed JSON: leave empty.
        }
        // Keep legacy pages marked dirty so the first sharded write migrates all pages before
        // removing the legacy single-blob key.
      } else {
        c.dirtyPages.clear();
      }
    }
    c.messagesLoaded = true;
  }

  Future<void> _loadLocal(String name, {bool? lazy}) async {
    _convs.clear();
    _loadingMessages.clear();
    final key = _localKey;
    final sealed = await store.getBytes('convs.$name');
    if (sealed == null || key == null) return;
    try {
      final opened = await core.vaultOpenAsync(key, 'convs:$name', sealed);
      final list = jsonDecode(utf8.decode(opened)) as List;
      final loaded = <Conversation>[];
      for (final j in list.cast<Map<String, dynamic>>()) {
        final c = Conversation.fromMeta(j)..messagesLoaded = false;
        _convs[c.id] = c;
        loaded.add(c);
      }
      // Hydrate small accounts (and in-memory test stores) immediately; for large accounts, load
      // the first few chats synchronously for instant first paint and prefetch the rest lazily.
      final useLazy = lazy ?? (store is! MemoryStore && loaded.length > _eagerHydrateLimit);
      final eagerCount = useLazy ? _eagerHydrateLimit : loaded.length;
      for (var i = 0; i < eagerCount && i < loaded.length; i++) {
        await _loadMessagesFor(loaded[i], name, key);
      }
      if (useLazy && loaded.length > eagerCount) {
        final rest = [for (var i = eagerCount; i < loaded.length; i++) loaded[i].id];
        unawaited(_prefetchMessages(rest, name));
      }
    } on CoreException {
      // Unreadable local history (for example the keystore was reset): start clean; the server
      // log and archive still hold the encrypted messages.
      _convs.clear();
    }
  }

  Future<void> _prefetchMessages(List<String> convIds, String sessionUser) async {
    var sinceNotify = 0;
    for (final id in convIds) {
      if (_disposed || username != sessionUser) return;
      await Future<void>.delayed(Duration.zero);
      if (_disposed || username != sessionUser) return;
      final c = _convs[id];
      final key = _localKey;
      if (c == null || c.messagesLoaded || key == null) continue;
      final existing = _loadingMessages[id];
      if (existing != null) {
        await existing;
        continue;
      }
      final fut = _loadMessagesFor(c, sessionUser, key).whenComplete(() {
        _loadingMessages.remove(id);
      });
      _loadingMessages[id] = fut;
      await fut;
      if (_disposed || username != sessionUser) return;
      sinceNotify++;
      if (id == openConversationId || sinceNotify >= 8) {
        sinceNotify = 0;
        _notifyStateChange(mlsChanged: false);
      }
    }
    if (sinceNotify > 0 && !_disposed && username == sessionUser) {
      _notifyStateChange(mlsChanged: false);
    }
  }

  // ------------------------------------------------------------- realtime

  void _startRealtime() {
    final rt = Realtime(api.webSocketUri, api.token!);
    _rt = rt;
    _subs
      ..add(rt.status.listen((s) {
        link = s;
        _notifyStateChange(mlsChanged: false);
        if (s == RealtimeStatus.online && phase == Phase.signedIn) {
          if (calls.enabled == null) unawaited(loadCallsConfig());
          if (_pushSessionInit[this] != true || push.config == null) {
            _pushSessionInit[this] = true;
            unawaited(pushOnSignedIn());
          } else if (push._lastSyncedVoipKey == null) {
            unawaited(_syncVoipToken());
          }
          unawaited(_ensureKeyPackages());
          _enqueue(_refresh);
        }
      }))
      ..add(rt.events.listen((e) => _enqueue(() => _onEvent(e))));
    rt.start();
  }

  /// Events are processed strictly one at a time, in arrival order.
  Future<void> _enqueue(Future<void> Function() job) {
    _queue = _queue
        .then((_) => runZoned(job, zoneValues: {YapApp._queueZoneKey: this}))
        .catchError((Object e, StackTrace st) {
      onBackgroundError?.call(e, st);
    });
    return _queue;
  }

  /// Like [_enqueue], but hands the result (or error) back to the caller. Used for work that
  /// must not interleave with incoming events, such as MLS encryption or approving a device.
  /// Re-entrant when already running inside this app's event queue.
  Future<T> _exclusive<T>(Future<T> Function() job) {
    if (Zone.current[YapApp._queueZoneKey] == this) {
      return job();
    }
    final done = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        done.complete(await runZoned(job, zoneValues: {YapApp._queueZoneKey: this}));
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<void> _onEvent(Map<String, dynamic> e) async {
    // A device that is still waiting for approval reads nothing: its welcomes are collected
    // after approval (joining early would spend the one-time key package for no result).
    final conversationTraffic = const {'welcome', 'msg', 'member', 'typing'}.contains(e['t']);
    if (conversationTraffic && (_deviceState != DeviceState.approved || phase != Phase.signedIn)) return;
    switch (e['t']) {
      case 'welcome':
        await _handleWelcome(e['id'] as int, e['c'] as String, b64d(e['d'] as String), e['join_seq'] as int);
      case 'msg':
        await _handleLog(e['c'] as String, LogEntryDto(seq: e['seq'] as int, kind: e['k'] as int, data: b64d(e['d'] as String)));
      case 'member':
        final c = _convs[e['c'] as String];
        final who = (e['u'] as String?) ?? '';
        final state = e['s'] as String;
        if (c != null && c.isGroup) {
          await _onGroupMember(c, who, state);
        } else if (c != null && state == 'declined') {
          c.state = ConversationState.declined;
          if (who.isNotEmpty) _setMember(c, who, 'declined');
          c.touch();
          await _saveConvs();
          _notifyStateChange(mlsChanged: false);
        } else if (c != null && state == 'joined') {
          if (c.state == ConversationState.declined) {
            c.state = ConversationState.joined;
          }
          if (who.isNotEmpty) _setMember(c, who, 'joined');
          c.touch();
          await _saveConvs();
          _notifyStateChange(mlsChanged: false);
          if (who.isNotEmpty && who != username) {
            unawaited(_shareOwnAvatarTo(c, force: hasOwnAvatar));
          }
        }
      case 'typing':
        _handleTyping(e['c'] as String, e['f'] as String);
      case 'link_request' || 'devices_changed':
        await _loadPendingLinks();
      case 'approved':
        await _completeLinking();
      case 'revoked':
        await _handleRevoked();
    }
  }

  /// Reconcile with the server: new conversations, pending welcomes, missed messages, history.
  Future<void> _refresh() async {
    if (_device == null || _deviceState != DeviceState.approved || _histKey == null) return;
    unawaited(_pullSettings()); // synced settings are checked on every (re)connect
    unawaited(refreshBlocks().catchError((Object _) {})); // and the block list
    try {
      for (final w in await api.welcomes()) {
        await _handleWelcome(w.id, w.conversationId, w.data, w.joinSeq);
      }
      final server = {for (final d in await api.conversations()) d.id: d};
      final newlyJoinedAvatarConvs = <Conversation>[];
      for (final c in _convs.values.toList()) {
        final d = server[c.id];
        if (d == null) {
          if (c.isGroup && c.state == ConversationState.joined) {
            // The server no longer lists a group this account was in: it removed this account.
            // The history stays readable; nothing new arrives.
            c.stale = true;
            c.touch();
            continue;
          }
          if (c.state != ConversationState.declined) {
            _convs.remove(c.id);
            continue;
          }
        } else {
          final prevJoinedOthers = {
            for (final m in c.members)
              if (m.username != username && m.state == 'joined') m.username,
          };
          _applyDto(c, d);
          if (d.state == 'joined' && c.state == ConversationState.invited) {
            c.state = ConversationState.joined;
            c.touch();
            scheduleReceipts(c);
          }
          if (c.members.any(
            (m) => m.username != username && m.state == 'joined' && !prevJoinedOthers.contains(m.username),
          )) {
            newlyJoinedAvatarConvs.add(c);
          }
        }
      }
      // A conversation the account is in but this device has no encryption state for (its keys
      // were reset with the recovery key): keep it as a read-only record from the archive.
      for (final d in server.values) {
        if (_convs.containsKey(d.id) || d.state != 'joined') continue;
        final c = Conversation(id: d.id, peer: 'unknown', state: ConversationState.joined, stale: true, archiveUntil: d.lastSeq);
        _applyDto(c, d);
        _convs[d.id] = c;
      }
      for (final c in _convs.values.toList()) {
        if (c.state == ConversationState.declined) continue;
        final d = server[c.id];
        if (!c.stale && d != null && d.lastSeq > c.lastSeq) await _fetchMissing(c);
        if (c.archiveSeq < c.archiveUntil) await _importArchive(c);
        if (c.decryptFailedSeqs.isNotEmpty) unawaited(_healDecryptFailures(c));
      }
      // Members who left or declined: finish their removal (MLS), now that the log is caught up.
      for (final c in _convs.values.toList()) {
        await _finalizeDepartures(c);
      }
      // A delete made before a restart, whose undo window did not finish, commits now.
      if (pendingDelete == null) {
        final intent = await _readIntent();
        if (intent != null) await _commitDeleteNow(intent);
      }
      await _retryArchiveErasures();
      await _saveConvs();
      _notifyStateChange(mlsChanged: false);
      unawaited(_flushArchive());
      unawaited(_sweepExpired());
      unawaited(() async {
        for (final c in newlyJoinedAvatarConvs) {
          await _shareOwnAvatarTo(c, force: hasOwnAvatar);
        }
        await _shareOwnAvatarToEligibleChats();
      }());
    } on ApiException {
      // Offline or session expired; the realtime layer reconnects and we refresh again.
    }
  }

  Future<void> _handleWelcome(int welcomeId, String convId, Uint8List welcome, int joinSeq) async {
    final existing = _convs[convId];
    final shouldJoin = existing == null ||
        existing.stale ||
        joinSeq > existing.lastSeq ||
        !_stillInGroup(existing);
    if (shouldJoin) {
      // Ask the server about the conversation first: joining spends a one-time key package, so
      // nothing that can fail on the network may come after it.
      final dto = (await api.conversations()).where((d) => d.id == convId).firstOrNull;
      final expectedGid = uuidBytes(convId);
      final Uint8List joinedGroupId;
      try {
        joinedGroupId = core.convJoin(_device!, welcome, expectedGroupId: expectedGid);
      } on CoreException catch (e, st) {
        // Not for this device's keys, mismatched group id, or stale epoch downgrade; leave it
        // for the server to age out. Reported so genuine failures are visible to diagnostics.
        onBackgroundError?.call(e, st);
        return;
      }
      // Verify the MLS group id inside the Welcome matches the server's conversation id before
      // persisting the device state or adding the conversation.
      if (!listEquals(joinedGroupId, expectedGid)) {
        onBackgroundError?.call(
          StateError('Welcome group_id mismatch for conversation $convId'),
          StackTrace.current,
        );
        return;
      }
      final state = dto?.state == 'joined' ? ConversationState.joined : ConversationState.invited;
      if (existing != null) {
        existing
          ..stale = false
          ..pendingCommitHash = null
          ..state = state
          ..lastSeq = joinSeq
          ..archiveUntil = joinSeq > existing.archiveUntil ? joinSeq : existing.archiveUntil;
        if (dto != null) _applyDto(existing, dto);
        existing.touch();
      } else {
        final c = Conversation(id: convId, peer: 'unknown', state: state, lastSeq: joinSeq, archiveUntil: joinSeq);
        if (dto != null) _applyDto(c, dto);
        _convs[convId] = c;
      }
      await _saveDeviceAndConvs();
    }
    await api.deleteWelcome(welcomeId);
    // Messages from before this device joined cannot be decrypted; the archive has them.
    final c = _convs[convId];
    if (c != null && c.archiveSeq < c.archiveUntil) await _importArchive(c);
    _notifyStateChange(mlsChanged: true);
  }

  /// Tests only: invoke Welcome handling directly to verify group_id matching and error guards.
  @visibleForTesting
  Future<void> debugHandleWelcome(int welcomeId, String convId, Uint8List welcome, int joinSeq) =>
      _handleWelcome(welcomeId, convId, welcome, joinSeq);

  Future<void> _handleLog(String convId, LogEntryDto entry) async {
    final c = _convs[convId];
    if (c == null || c.stale || entry.seq <= c.lastSeq) return;
    final gap = [for (var s = c.lastSeq + 1; s < entry.seq; s++) if (!c.sentSeqs.contains(s)) s];
    if (gap.isNotEmpty) {
      await _fetchMissing(c, liveFromSeq: entry.seq, liveRecentCalls: true);
      return;
    }
    await _applyEntry(c, entry, live: true);
  }

  /// Fetch and apply everything after what we have processed, in order, persisting once per batch.
  /// When [liveFromSeq] is set (a gap triggered by a live event), entries at/after it — plus recent
  /// call rings within [_ringMaxAge] when [liveRecentCalls] is true — are treated as live.
  Future<void> _fetchMissing(Conversation c, {int? liveFromSeq, bool liveRecentCalls = false}) async {
    if (!c.messagesLoaded) await ensureMessagesLoaded(c.id);
    while (true) {
      if (_disposed || _device == null) return;
      final batch = await api.messages(c.id, c.lastSeq);
      if (batch.isEmpty) break;
      final summary = _EntryOutcome();
      var processed = 0;
      for (final e in batch) {
        if (_disposed || _device == null) return;
        final isLive = liveFromSeq != null && e.seq >= liveFromSeq;
        _applyEntryCore(c, e, summary, live: isLive, liveRecentCalls: liveRecentCalls);
        processed++;
        if (processed % _batchYieldStride == 0 && processed < batch.length) {
          await Future<void>.delayed(Duration.zero);
        }
        if (c.stale) break;
      }
      if (_disposed || _device == null) return;
      if (summary.advanced) {
        // Persist the advanced MLS state, dirty message pages, and convs atomically before acking.
        await _saveReceiveBatch(c, messagesChanged: summary.messagesChanged);
        _rt?.sendAck(c.id, c.lastSeq);
        _armExpiry();
        if (summary.typingChanged) _typingDirtyConvs.add(c.id);
        _notifyStateChange(mlsChanged: summary.mlsChanged, forceCall: summary.callChanged);
        unawaited(_flushArchive());
        if (summary.decryptFailed) unawaited(_healDecryptFailures(c));
      }
      if (c.stale || batch.length < 200) break;
    }
  }

  Future<void> _applyEntry(Conversation c, LogEntryDto e, {bool live = false}) async {
    if (!c.messagesLoaded) await ensureMessagesLoaded(c.id);
    final outcome = _EntryOutcome();
    _applyEntryCore(c, e, outcome, live: live, liveRecentCalls: false);
    if (!outcome.advanced) return;
    // Persist the advanced MLS state, dirty message pages, and convs atomically before acking.
    await _saveReceiveBatch(c, messagesChanged: outcome.messagesChanged);
    _rt?.sendAck(c.id, c.lastSeq);
    _armExpiry();
    if (outcome.typingChanged) _typingDirtyConvs.add(c.id);
    _notifyStateChange(mlsChanged: outcome.mlsChanged, forceCall: outcome.callChanged);
    unawaited(_flushArchive());
    if (outcome.decryptFailed) unawaited(_healDecryptFailures(c));
  }

  /// Pure in-memory application of one log entry (no storage writes or notifications).
  void _applyEntryCore(
    Conversation c,
    LogEntryDto e,
    _EntryOutcome out, {
    required bool live,
    required bool liveRecentCalls,
  }) {
    if (e.seq <= c.lastSeq || c.sentSeqs.contains(e.seq)) {
      final before = c.lastSeq;
      _advanceOwn(c);
      if (c.lastSeq > before) out.advanced = true;
      return;
    }
    if (c.stale) {
      // This device left the encryption group (removed): later entries cannot be read here.
      c.lastSeq = e.seq;
      out.advanced = true;
      return;
    }
    final gid = uuidBytes(c.id);
    // Hidden: a deleted chat's history, or a message this device deleted for itself.
    final hidden = e.kind == 1 && (e.seq <= settings.prefOf(c.id).deletedUpTo || c.isHiddenSeq(e.seq));
    if (e.kind == 1) {
      try {
        final outDec = core.convDecrypt(_device!, gid, e.data);
        final decoded = jsonDecode(utf8.decode(outDec.plaintext));
        if (decoded is! Map) throw const FormatException('payload is not a JSON object');
        final j = Map<String, dynamic>.from(decoded);
        final ts = _parseSafeTimestamp(j['ts']);
        final body = j['body'];
        if (ts == null || body is! String) throw const FormatException('missing or invalid ts/body');
        // MLS authenticates who sent this. A message from another device of this account is
        // ours, even though this device did not write it.
        final who = outDec.sender.split('/').first;
        final mine = who == username;
        final ctl = j['ctl'] is String ? j['ctl'] as String : null;
        final m = ChatMessage(
          seq: e.seq,
          mine: mine,
          time: ts,
          text: body,
          attachments: Attachment.listFromJson(j['att']).take(maxAttachmentsPerMessage).toList(),
          previews: LinkPreview.listFromJson(j['pv']).take(3).toList(),
          sender: who,
          ctl: ctl,
          data: j['cd'] is Map ? Map<String, dynamic>.from(j['cd'] as Map) : null,
          ex: j['ex'] is int ? (j['ex'] as int).clamp(0, maxTimerSeconds) : 0,
          rp: replyToFromJson(j['rp']),
        );
        // A deleted chat: everything up to its marker is dropped here (not added, counted, archived
        // or notified). Only state messages still apply, so a replayed group name or timer is kept.
        if (hidden) {
          if (ctl != null && ctl != 'call') {
            _applyControl(c, m);
            if (_controlMutatesMessages(ctl)) out.messagesChanged = true;
          }
        } else {
          // Control messages (receipts, group name, timers) change state; only `sys` lines are shown.
          // A timed message already past its time is never shown (see app_state_expiry.dart).
          final expired = _alreadyExpired(m);
          if ((ctl == null || m.isSystem) && !c.hasSeq(e.seq) && !expired) {
            c.addMessage(m);
            out.messagesChanged = true;
            if (live &&
                !mine &&
                ctl == null &&
                settings.sounds &&
                foreground &&
                calls.session == null &&
                !isMuted(c.id) &&
                !isHiddenFromBlocked(m)) {
              unawaited(_messageSounds.play(incoming: true));
            }
            if (!mine && ctl == null && openConversationId != c.id && !isMuted(c.id) && !isHiddenFromBlocked(m)) {
              c.unread++;
            }
          }
          if (ctl != null) {
            final controlLive = live || (ctl == 'call' && liveRecentCalls && _isFreshRing(m.time));
            _applyControl(c, m, live: controlLive);
            if (_controlMutatesMessages(ctl)) out.messagesChanged = true;
            if (ctl == 'call') out.callChanged = true;
          }
          if (!mine && ctl == null) _noteIncoming(c, e.seq);
          // Receipts and call signals are never archived: they only matter while the people involved are around.
          if (ctl != 'rcpt' && ctl != 'call' && !expired) _archiveQueue.add((conv: c.id, message: m));
        }
        if (!mine && ctl == null && c.typers.remove(who) != null) {
          out.typingChanged = true;
        }
      } on CoreException catch (ex, st) {
        if (!ex.isOwnMessage && !hidden) {
          diagnostics.record('mls', 'decrypt.failed', ex.message);
          onBackgroundError?.call(ex, st);
          c.recordDecryptFailure(e.seq);
          c.addMessage(ChatMessage(
              seq: e.seq, mine: false, time: DateTime.now(), text: 'This message could not be decrypted.'));
          out.messagesChanged = true;
          out.decryptFailed = true;
        }
      } on FormatException {
        if (!hidden) {
          c.addMessage(ChatMessage(seq: e.seq, mine: false, time: DateTime.now(), text: '(unsupported message)'));
          out.messagesChanged = true;
        }
      } on TypeError {
        if (!hidden) {
          c.addMessage(ChatMessage(seq: e.seq, mine: false, time: DateTime.now(), text: '(unsupported message)'));
          out.messagesChanged = true;
        }
      } on ArgumentError {
        if (!hidden) {
          c.addMessage(ChatMessage(seq: e.seq, mine: false, time: DateTime.now(), text: '(unsupported message)'));
          out.messagesChanged = true;
        }
      }
    } else {
      out.mlsChanged = true;
      final matchedPending = c.pendingCommitHash != null && _commitHash(e.data) == c.pendingCommitHash;
      if (matchedPending) {
        try {
          core.convCommitConfirm(_device!, gid);
        } on CoreException catch (ex) {
          diagnostics.record('mls', 'commit.apply_failed', ex.message);
        }
        c.pendingCommitHash = null;
      } else {
        try {
          core.convApplyCommit(_device!, gid, e.data);
          c.pendingCommitHash = null;
        } on CoreException catch (ex) {
          diagnostics.record('mls', 'commit.apply_failed', ex.message);
        }
      }
      // A Remove commit naming this device: the group is read-only from here on.
      if (c.isGroup && !_stillInGroup(c)) {
        c.stale = true;
        c.touch();
      }
    }
    c.lastSeq = e.seq;
    _advanceOwn(c);
    out.advanced = true;
  }

  bool _controlMutatesMessages(String ctl) =>
      ctl == 'retract' || ctl == 'edit' || ctl == 'react' || ctl == 'pin';

  bool _isFreshRing(DateTime at) {
    final age = _now().difference(at);
    return age < _ringMaxAge && age >= const Duration(seconds: -10);
  }

  /// Skip over sequence numbers this device sent itself.
  void _advanceOwn(Conversation c) {
    while (c.sentSeqs.contains(c.lastSeq + 1)) {
      c.lastSeq++;
    }
    c.sentSeqs.removeWhere((s) => s <= c.lastSeq);
  }
}
