// Local persistence, the realtime connection and the encrypted log: part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppSync on YapApp {
  // --------------------------------------------------- local persistence

  Future<void> _saveDevice() async {
    await store.putBytes('device.$username', core.deviceExport(_device!, _localKey!));
  }

  Future<void> _saveConvs() async {
    final meta = jsonEncode([for (final c in _convs.values) c.metaJson()]);
    await store.putBytes(
        'convs.$username', core.vaultSeal(_localKey!, 'convs:$username', Uint8List.fromList(utf8.encode(meta))));
  }

  Future<void> _saveMessages(Conversation c) async {
    final json = jsonEncode([for (final m in c.messages) m.toJson()]);
    await store.putBytes('msgs.$username.${c.id}',
        core.vaultSeal(_localKey!, 'msgs:$username:${c.id}', Uint8List.fromList(utf8.encode(json))));
  }

  Future<void> _loadLocal(String name) async {
    _convs.clear();
    final sealed = await store.getBytes('convs.$name');
    if (sealed == null) return;
    try {
      final list = jsonDecode(utf8.decode(core.vaultOpen(_localKey!, 'convs:$name', sealed))) as List;
      for (final j in list.cast<Map<String, dynamic>>()) {
        final c = Conversation.fromMeta(j);
        final raw = await store.getBytes('msgs.$name.${c.id}');
        if (raw != null) {
          final msgs = jsonDecode(utf8.decode(core.vaultOpen(_localKey!, 'msgs:$name:${c.id}', raw))) as List;
          for (final m in msgs.cast<Map<String, dynamic>>()) {
            final cm = ChatMessage.fromJson(m);
            // Stored before messages carried their author: our own are ours.
            if (cm.sender.isEmpty && cm.mine) cm.sender = name;
            c.addMessage(cm);
          }
        }
        _convs[c.id] = c;
      }
    } on CoreException {
      // Unreadable local history (for example the keystore was reset): start clean; the server
      // log and archive still hold the encrypted messages.
      _convs.clear();
    }
  }

  // ------------------------------------------------------------- realtime

  void _startRealtime() {
    final rt = Realtime(api.webSocketUri, api.token!);
    _rt = rt;
    _subs
      ..add(rt.status.listen((s) {
        link = s;
        notifyListeners();
        if (s == RealtimeStatus.online && phase == Phase.signedIn) _enqueue(_refresh);
      }))
      ..add(rt.events.listen((e) => _enqueue(() => _onEvent(e))));
    rt.start();
  }

  /// Events are processed strictly one at a time, in arrival order.
  Future<void> _enqueue(Future<void> Function() job) {
    _queue = _queue.then((_) => job()).catchError((Object e, StackTrace st) {
      onBackgroundError?.call(e, st);
    });
    return _queue;
  }

  /// Like [_enqueue], but hands the result (or error) back to the caller. Used for work that
  /// must not interleave with incoming events, such as approving a device.
  Future<T> _exclusive<T>(Future<T> Function() job) {
    final done = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        done.complete(await job());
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
        if (c != null && c.isGroup) {
          await _onGroupMember(c, (e['u'] as String?) ?? '', e['s'] as String);
        } else if (c != null && e['s'] == 'declined') {
          c.state = ConversationState.declined;
          await _saveConvs();
          notifyListeners();
        } else if (c != null && e['s'] == 'joined' && c.state == ConversationState.declined) {
          c.state = ConversationState.joined;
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
      for (final c in _convs.values.toList()) {
        final d = server[c.id];
        if (d == null) {
          if (c.isGroup && c.state == ConversationState.joined) {
            // The server no longer lists a group this account was in: it removed this account.
            // The history stays readable; nothing new arrives.
            c.stale = true;
            continue;
          }
          if (c.state != ConversationState.declined) {
            _convs.remove(c.id);
            continue;
          }
        } else {
          _applyDto(c, d);
          if (d.state == 'joined' && c.state == ConversationState.invited) {
            c.state = ConversationState.joined;
            scheduleReceipts(c);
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
      notifyListeners();
      unawaited(_flushArchive());
      unawaited(_sweepExpired());
    } on ApiException {
      // Offline or session expired; the realtime layer reconnects and we refresh again.
    }
  }

  Future<void> _handleWelcome(int welcomeId, String convId, Uint8List welcome, int joinSeq) async {
    final existing = _convs[convId];
    if (existing == null || existing.stale) {
      // Ask the server about the conversation first: joining spends a one-time key package, so
      // nothing that can fail on the network may come after it.
      final dto = (await api.conversations()).where((d) => d.id == convId).firstOrNull;
      try {
        core.convJoin(_device!, welcome);
      } on CoreException catch (e, st) {
        // Not for this device's keys; leave it for the server to age out. Reported so that a
        // genuine failure (as opposed to a stray welcome) is visible to diagnostics.
        onBackgroundError?.call(e, st);
        return;
      }
      await _saveDevice();
      final state = dto?.state == 'joined' ? ConversationState.joined : ConversationState.invited;
      if (existing != null) {
        existing
          ..stale = false
          ..state = state
          ..lastSeq = joinSeq
          ..archiveUntil = joinSeq;
        if (dto != null) _applyDto(existing, dto);
      } else {
        final c = Conversation(id: convId, peer: 'unknown', state: state, lastSeq: joinSeq, archiveUntil: joinSeq);
        if (dto != null) _applyDto(c, dto);
        _convs[convId] = c;
      }
      await _saveConvs();
    }
    await api.deleteWelcome(welcomeId);
    // Messages from before this device joined cannot be decrypted; the archive has them.
    final c = _convs[convId];
    if (c != null && c.archiveSeq < c.archiveUntil) await _importArchive(c);
    notifyListeners();
  }

  Future<void> _handleLog(String convId, LogEntryDto entry) async {
    final c = _convs[convId];
    if (c == null || c.stale || entry.seq <= c.lastSeq) return;
    final gap = [for (var s = c.lastSeq + 1; s < entry.seq; s++) if (!c.sentSeqs.contains(s)) s];
    if (gap.isNotEmpty) {
      await _fetchMissing(c);
      return;
    }
    await _applyEntry(c, entry, live: true);
  }

  /// Fetch and apply everything after what we have processed, in order.
  Future<void> _fetchMissing(Conversation c) async {
    while (true) {
      final batch = await api.messages(c.id, c.lastSeq);
      if (batch.isEmpty) break;
      for (final e in batch) {
        await _applyEntry(c, e);
      }
      if (c.stale) break;
      if (batch.length < 200) break;
    }
  }

  Future<void> _applyEntry(Conversation c, LogEntryDto e, {bool live = false}) async {
    if (e.seq <= c.lastSeq || c.sentSeqs.contains(e.seq)) {
      _advanceOwn(c);
      return;
    }
    if (c.stale) {
      // This device left the encryption group (removed): later entries cannot be read here.
      c.lastSeq = e.seq;
      return;
    }
    final gid = uuidBytes(c.id);
    // Hidden: a deleted chat's history, or a message this device deleted for itself.
    final hidden = e.kind == 1 && (e.seq <= settings.prefOf(c.id).deletedUpTo || c.isHiddenSeq(e.seq));
    if (e.kind == 1) {
      try {
        final out = core.convDecrypt(_device!, gid, e.data);
        final j = jsonDecode(utf8.decode(out.plaintext)) as Map<String, dynamic>;
        // MLS authenticates who sent this. A message from another device of this account is
        // ours, even though this device did not write it.
        final who = out.sender.split('/').first;
        final mine = who == username;
        final ctl = j['ctl'] is String ? j['ctl'] as String : null;
        final m = ChatMessage(
          seq: e.seq,
          mine: mine,
          time: DateTime.fromMillisecondsSinceEpoch(j['ts'] as int),
          text: j['body'] as String,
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
          if (ctl != null && ctl != 'call') _applyControl(c, m);
        } else {
          // Control messages (receipts, group name, timers) change state; only `sys` lines are shown.
          // A timed message already past its time is never shown (see app_state_expiry.dart).
          final expired = _alreadyExpired(m);
          if ((ctl == null || m.isSystem) && !c.hasSeq(e.seq) && !expired) {
            c.addMessage(m);
            if (live && !mine && ctl == null && settings.sounds && foreground && calls.session == null && !isMuted(c.id) && !isHiddenFromBlocked(m)) {
              unawaited(_messageSounds.play(incoming: true));
            }
            if (!mine && ctl == null && openConversationId != c.id && !isMuted(c.id) && !isHiddenFromBlocked(m)) {
              c.unread++;
            }
          }
          if (ctl != null) _applyControl(c, m, live: live);
          if (!mine && ctl == null) _noteIncoming(c, e.seq);
          // Receipts and call signals are never archived: they only matter while the people involved are around.
          if (ctl != 'rcpt' && ctl != 'call' && !expired) _archiveQueue.add((conv: c.id, message: m));
        }
        if (!mine && ctl == null) c.typers.remove(who);
      } on CoreException catch (ex) {
        if (!ex.isOwnMessage && !hidden) {
          c.addMessage(ChatMessage(
              seq: e.seq, mine: false, time: DateTime.now(), text: 'This message could not be decrypted.'));
        }
      } on FormatException {
        if (!hidden) c.addMessage(ChatMessage(seq: e.seq, mine: false, time: DateTime.now(), text: '(unsupported message)'));
      }
    } else {
      try {
        core.convApplyCommit(_device!, gid, e.data);
      } on CoreException {
        // Already reflected, or not for us.
      }
      // A Remove commit naming this device: the group is read-only from here on.
      if (c.isGroup && !_stillInGroup(c)) c.stale = true;
    }
    c.lastSeq = e.seq;
    _advanceOwn(c);
    // Persist the advanced MLS state before telling the server we have it.
    await _saveDevice();
    await _saveMessages(c);
    await _saveConvs();
    _rt?.sendAck(c.id, c.lastSeq);
    notifyListeners();
    _armExpiry();
    unawaited(_flushArchive());
  }

  /// Skip over sequence numbers this device sent itself.
  void _advanceOwn(Conversation c) {
    while (c.sentSeqs.contains(c.lastSeq + 1)) {
      c.lastSeq++;
    }
    c.sentSeqs.removeWhere((s) => s <= c.lastSeq);
  }
}
