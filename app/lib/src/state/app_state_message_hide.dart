// "Delete for me": one message removed from this device only. The other people in the chat keep
// theirs, and other devices of this account keep theirs until they delete it themselves. The hidden
// sequence number is stored with the conversation's local meta, so log replay and the archive import
// never bring the message back. Part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppMessageHide on YapApp {
  /// Delete message [seq] of [conversationId] for this device only.
  ///
  /// The server's archive row is deleted first: if that fails the message stays and the error is
  /// thrown, so nothing is half done. Then the message leaves the chat, its cached attachment bytes
  /// are forgotten, and the sequence number is remembered as hidden. Nothing is sent to the chat.
  /// Attachments are not deleted on the server here, since other people in the chat may still use them.
  Future<void> deleteMessageForMe(String conversationId, int seq) async {
    final c = _convs[conversationId];
    if (c == null) return;
    if (!c.messagesLoaded) await ensureMessagesLoaded(c.id);
    final m = c.messageAt(seq);
    await api.deleteArchive(c.id, [seq]);
    if (m != null) {
      final unreadSeqs = _unreadIncomingSeqs(c);
      for (final a in m.attachments) {
        _forgetCachedBlob(a.id);
      }
      for (final p in m.previews) {
        if (p.image != null) _forgetCachedBlob(p.image!.id);
      }
      if (unreadSeqs.contains(m.seq) && c.unread > 0) c.unread--;
    }
    c.hideSeq(seq);
    _archiveQueue.removeWhere((e) => e.conv == c.id && e.message.seq == seq);
    await _saveMessages(c);
    await _saveConvs();
    _notifyStateChange(mlsChanged: false);
  }

  /// Tests only: forget what is in memory and load this account's stored chats again, as after a
  /// restart. The local key must be set first (see [debugSetLocalKey]).
  @visibleForTesting
  Future<void> debugReloadLocal({bool? lazy}) async {
    await flushPendingSaves();
    await _loadLocal(username!, lazy: lazy);
  }
}
