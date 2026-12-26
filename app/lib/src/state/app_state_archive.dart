// The encrypted history archive: part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppArchive on YapApp {
  // ------------------------------------------------------- history archive

  Future<Uint8List> _sealArchiveAsync(String conv, ChatMessage m) => core.vaultSealAsync(
        _histKey!,
        'arch:$conv:${m.seq}',
        Uint8List.fromList(utf8.encode(jsonEncode(archiveRow(m)))),
      );

  /// The archive's copy of [m] (before sealing). Controls are archived too, so a device that reads
  /// the archive replays them and ends up with the same messages (see [_applyArchiveRow]).
  static Map<String, dynamic> archiveRow(ChatMessage m) => {
        'f': m.mine ? 'me' : 'them',
        if (m.sender.isNotEmpty) 'u': m.sender,
        if (m.ctl != null) 'c': m.ctl,
        if (m.data != null) 'd': m.data,
        if (m.ex > 0) 'ex': m.ex,
        if (m.rp != null) 'rp': m.rp,
        if (m.edited) 'ed': true,
        if (m.retracted) 'rt': true,
        't': m.time.millisecondsSinceEpoch,
        'x': m.text,
        if (m.attachments.isNotEmpty) 'a': [for (final a in m.attachments) a.toJson()],
        if (m.previews.isNotEmpty) 'p': [for (final p in m.previews) p.toJson()],
      };

  /// Apply one decrypted archive row for [c]. Returns whether anything changed. Rows are replayed
  /// in sequence order, but every handler is order-independent, so the result is the same either way.
  /// Malformed rows are ignored safely so poison-pill data never blocks archive import.
  bool _applyArchiveRow(Conversation c, int seq, Map<String, dynamic> j) {
    // Deleted for me on this device (see app_state_message_hide.dart): not brought back.
    if (c.isHiddenSeq(seq)) return false;
    final ts = _parseSafeTimestamp(j['t']);
    final text = j['x'];
    if (ts == null || text is! String) return false;
    final retracted = j['rt'] == true;
    final edited = !retracted && j['ed'] == true;
    final m = ChatMessage(
      seq: seq,
      mine: j['f'] == 'me',
      time: ts,
      text: retracted ? '' : text,
      attachments: retracted ? const [] : Attachment.listFromJson(j['a']).take(maxAttachmentsPerMessage).toList(),
      previews: retracted ? const [] : LinkPreview.listFromJson(j['p']).take(3).toList(),
      sender: j['u'] is String ? j['u'] as String : (j['f'] == 'me' ? username ?? '' : ''),
      ctl: j['c'] is String ? j['c'] as String : null,
      data: j['d'] is Map ? Map<String, dynamic>.from(j['d'] as Map) : null,
      ex: j['ex'] is int ? (j['ex'] as int).clamp(0, maxTimerSeconds) : 0,
      rp: retracted ? null : (j['rp'] is int && (j['rp'] as int) > 0 ? j['rp'] as int : null),
      edited: edited,
      retracted: retracted,
    );
    // Past its timer: dropped, as it was dropped on this device or on the others.
    if (_alreadyExpired(m)) return false;
    if (m.ctl == null || m.isSystem) c.addMessage(m);
    if (m.ctl != null) _applyControl(c, m);
    return true;
  }

  /// Upload what this device has read to the account's archive (sealed under the history key,
  /// which the server never sees) so devices added later can read it. Transient failures are
  /// retried; permanent 4xx errors (400, 403, 404) are dropped instead of looping forever.
  Future<void> _flushArchive() async {
    if (_histKey == null || _deviceState != DeviceState.approved || _archiveQueue.isEmpty) return;
    final batch = List.of(_archiveQueue);
    _archiveQueue.clear();
    final byConv = <String, List<ChatMessage>>{};
    for (final item in batch) {
      byConv.putIfAbsent(item.conv, () => []).add(item.message);
    }
    for (final entry in byConv.entries) {
      for (var i = 0; i < entry.value.length; i += 100) {
        final chunk = entry.value.sublist(i, (i + 100).clamp(0, entry.value.length));
        try {
          final entries = <({int seq, Uint8List data})>[];
          for (final m in chunk) {
            if (_histKey == null) return;
            entries.add((seq: m.seq, data: await _sealArchiveAsync(entry.key, m)));
          }
          await api.putArchive(entry.key, entries);
        } on ApiException catch (e) {
          // Permanent rejection (bad request, left/declined chat, missing conversation): drop so
          // the queue cannot loop forever.
          if (e.status == 400 || e.status == 403 || e.status == 404) continue;
          _archiveQueue.addAll([for (final m in chunk) (conv: entry.key, message: m)]);
        }
      }
    }
  }

  /// Everything this device holds, to the archive (idempotent), before letting a new device in.
  Future<void> _archiveEverything() async {
    for (final c in _convs.values.toList()) {
      if (c.stale || c.state == ConversationState.declined) continue;
      await ensureMessagesLoaded(c.id);
      for (final m in c.messages) {
        _archiveQueue.add((conv: c.id, message: m));
      }
    }
    await _flushArchive();
    if (_archiveQueue.isNotEmpty) {
      throw ApiException(0, 'Could not back up your history to the server; check your connection and try again.');
    }
  }

  /// Fill in messages from before this device joined from the archive.
  Future<void> _importArchive(Conversation c) async {
    final histKey = _histKey;
    if (histKey == null) return;
    if (!c.messagesLoaded) await ensureMessagesLoaded(c.id);
    var changed = false;
    while (true) {
      final batch = await api.archive(c.id, c.archiveSeq);
      if (batch.isEmpty) break;
      for (final e in batch) {
        c.archiveSeq = e.seq;
        if (c.hasSeq(e.seq)) continue;
        // Deleted chat: its history is not brought back (see app_state_chat_actions.dart).
        if (e.seq <= settings.prefOf(c.id).deletedUpTo) continue;
        try {
          final opened = await core.vaultOpenAsync(histKey, 'arch:${c.id}:${e.seq}', e.data);
          final decoded = jsonDecode(utf8.decode(opened));
          if (decoded is! Map) continue;
          final j = Map<String, dynamic>.from(decoded);
          if (_applyArchiveRow(c, e.seq, j)) changed = true;
        } on CoreException {
          // Not sealed under our key (or tampered with): skip it.
        } on FormatException {
          // Malformed JSON: skip it without failing the rest of the archive.
        } on TypeError {
          // Unexpected field types: skip it.
        } on ArgumentError {
          // Invalid timestamp range: skip it.
        }
      }
      if (batch.length < 200) break;
    }
    if (changed) {
      await _saveMessages(c);
      await _saveConvs();
    }
  }
}
