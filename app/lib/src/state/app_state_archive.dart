// The encrypted history archive: part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppArchive on YapApp {
  // ------------------------------------------------------- history archive

  Uint8List _sealArchive(String conv, ChatMessage m) => core.vaultSeal(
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
        't': m.time.millisecondsSinceEpoch,
        'x': m.text,
        if (m.attachments.isNotEmpty) 'a': [for (final a in m.attachments) a.toJson()],
        if (m.previews.isNotEmpty) 'p': [for (final p in m.previews) p.toJson()],
      };

  /// Apply one decrypted archive row for [c]. Returns whether anything changed. Rows are replayed
  /// in sequence order, but every handler is order-independent, so the result is the same either way.
  bool _applyArchiveRow(Conversation c, int seq, Map<String, dynamic> j) {
    // Deleted for me on this device (see app_state_message_hide.dart): not brought back.
    if (c.isHiddenSeq(seq)) return false;
    final m = ChatMessage(
      seq: seq,
      mine: j['f'] == 'me',
      time: DateTime.fromMillisecondsSinceEpoch(j['t'] as int),
      text: j['x'] as String,
      attachments: Attachment.listFromJson(j['a']).take(maxAttachmentsPerMessage).toList(),
      previews: LinkPreview.listFromJson(j['p']).take(3).toList(),
      sender: j['u'] is String ? j['u'] as String : (j['f'] == 'me' ? username ?? '' : ''),
      ctl: j['c'] is String ? j['c'] as String : null,
      data: j['d'] is Map ? Map<String, dynamic>.from(j['d'] as Map) : null,
      ex: j['ex'] is int ? j['ex'] as int : 0,
      rp: j['rp'] is int ? j['rp'] as int : null,
    );
    // Past its timer: dropped, as it was dropped on this device or on the others.
    if (_alreadyExpired(m)) return false;
    if (m.ctl == null || m.isSystem) c.addMessage(m);
    if (m.ctl != null) _applyControl(c, m);
    return true;
  }

  /// Upload what this device has read to the account's archive (sealed under the history key,
  /// which the server never sees) so devices added later can read it. Failures are retried.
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
          await api.putArchive(entry.key, [for (final m in chunk) (seq: m.seq, data: _sealArchive(entry.key, m))]);
        } on ApiException {
          _archiveQueue.addAll([for (final m in chunk) (conv: entry.key, message: m)]);
        }
      }
    }
  }

  /// Everything this device holds, to the archive (idempotent), before letting a new device in.
  Future<void> _archiveEverything() async {
    for (final c in _convs.values) {
      if (c.stale) continue;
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
    if (_histKey == null) return;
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
          final j = jsonDecode(utf8.decode(core.vaultOpen(_histKey!, 'arch:${c.id}:${e.seq}', e.data))) as Map<String, dynamic>;
          if (_applyArchiveRow(c, e.seq, j)) changed = true;
        } on CoreException {
          // Not sealed under our key (or tampered with): skip it.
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
