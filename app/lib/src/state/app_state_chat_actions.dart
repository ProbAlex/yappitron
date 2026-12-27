// Chat-level actions: pin, mute, mark unread, delete chat (with undo), the home list and its
// filters. What is synced is [ChatPref] in settings.dart. Part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

/// How long "Delete chat" waits before it commits, so that Undo can take it back.
const defaultDeleteUndoWindow = Duration(seconds: 6);

/// A chat waiting out its undo window. The UI shows it with an Undo button.
class PendingDelete {
  const PendingDelete({required this.conversationId, required this.at});
  final String conversationId;
  final DateTime at;
}

/// The home screen's filters.
enum ChatFilter { all, unread, groups, requests }

/// True when [m] was written by someone this account has blocked. Such messages are kept but not
/// shown, not counted as unread and not used for previews.
bool isSenderBlocked(ChatMessage m, Set<String> blocked) =>
    !m.mine && m.sender.isNotEmpty && blocked.contains(m.sender);

/// The newest message that is not hidden for a blocked sender, or null. Includes optimistic
/// pending messages so the chat list preview updates at 0ms when the user hits send.
ChatMessage? lastVisibleMessage(
  Conversation c, {
  Set<String> blocked = const {},
}) {
  ChatMessage? confirmed;
  for (var i = c.messages.length - 1; i >= 0; i--) {
    final m = c.messages[i];
    if (!isSenderBlocked(m, blocked)) {
      confirmed = m;
      break;
    }
  }
  if (c.pendingMessages.isEmpty) return confirmed;
  final pending = c.pendingMessages.last;
  if (confirmed == null) return pending;
  return !pending.time.isBefore(confirmed.time) ? pending : confirmed;
}

/// Whether [c] is a deleted chat: it has a delete marker and nothing visible newer than the marker.
/// A message that arrives later (seq above the marker) brings the chat back with only newer messages.
bool isChatDeleted(
  Conversation c,
  ChatPref pref, {
  Set<String> blocked = const {},
}) {
  final upTo = pref.deletedUpTo;
  if (upTo <= 0) return false;
  if (c.pendingMessages.isNotEmpty) return false;
  final last = lastVisibleMessage(c, blocked: blocked);
  return last == null || last.seq <= upTo;
}

/// Pinned chats first (the latest pin first), then everything by last activity (newest first).
/// Ties are broken by id, so the order is the same on every run.
List<Conversation> orderChats(
  Iterable<Conversation> chats,
  AppSettings settings, {
  Set<String> blocked = const {},
}) {
  final list = chats.toList();
  final activityMs = <String, int>{
    for (final c in list)
      c.id: lastVisibleMessage(c, blocked: blocked)?.time.millisecondsSinceEpoch ?? 0,
  };
  final pinnedAt = <String, int?>{
    for (final c in list) c.id: settings.prefOf(c.id).pinnedAt,
  };
  list.sort((a, b) {
    final pa = pinnedAt[a.id];
    final pb = pinnedAt[b.id];
    if (pa != null || pb != null) {
      if (pa == null) return 1;
      if (pb == null) return -1;
      final byPin = pb.compareTo(pa);
      if (byPin != 0) return byPin;
    }
    final byActivity = activityMs[b.id]!.compareTo(activityMs[a.id]!);
    return byActivity != 0 ? byActivity : a.id.compareTo(b.id);
  });
  return list;
}

/// Unread: new messages to see, or marked unread by the person.
bool isUnreadChat(Conversation c, AppSettings settings) =>
    c.unread > 0 || settings.prefOf(c.id).markedUnread;

/// The chats for one filter, keeping their order. `all` is every chat in the list, requests
/// included; `requests` are the invitations waiting for an answer.
List<Conversation> filterChats(
  Iterable<Conversation> chats,
  ChatFilter filter,
  AppSettings settings,
) => [
  for (final c in chats)
    if (switch (filter) {
      ChatFilter.all => true,
      ChatFilter.unread => isUnreadChat(c, settings),
      ChatFilter.groups => c.isGroup && c.state == ConversationState.joined,
      ChatFilter.requests => c.state == ConversationState.invited,
    })
      c,
];

extension YapAppChatActions on YapApp {
  // ------------------------------------------------------------ pin, mute

  /// Write one chat's synced state. An entry equal to the default is dropped.
  Future<void> _setPref(String id, ChatPref Function(ChatPref) change) =>
      updateSettings((s) {
        final next = change(s.prefOf(id));
        if (next.isDefault) {
          s.chatPrefs.remove(id);
        } else {
          s.chatPrefs[id] = next;
        }
      });

  Future<void> pinChat(String id) =>
      _setPref(id, (p) => p.copyWith(pinnedAt: _now().millisecondsSinceEpoch));

  Future<void> unpinChat(String id) =>
      _setPref(id, (p) => p.copyWith(pinnedAt: null));

  /// Silence a chat for [d]. Null means until the person turns it back on.
  Future<void> muteChat(String id, Duration? d) => _setPref(
    id,
    (p) => p.copyWith(
      muteUntil: d == null ? -1 : _now().add(d).millisecondsSinceEpoch,
    ),
  );

  Future<void> unmuteChat(String id) =>
      _setPref(id, (p) => p.copyWith(muteUntil: null));

  bool isMuted(String id) => settings.prefOf(id).isMutedAt(_now());

  // ------------------------------------------------------- mark read, unread

  Future<void> markChatUnread(String id) =>
      _setPref(id, (p) => p.copyWith(markedUnread: true));

  /// Cleared when the chat is opened (see [markRead]).
  Future<void> clearMarkedUnread(String id) =>
      _setPref(id, (p) => p.copyWith(markedUnread: false));

  /// Mutes from before the synced copy existed: a chat muted on this device is muted (until
  /// turned off) in the synced state, once. The old flag is then cleared and no longer written.
  Future<void> migrateLegacyMutes() async {
    final old = [
      for (final c in _convs.values)
        if (c.chat.muted) c,
    ];
    if (old.isEmpty) return;
    await updateSettings((s) {
      for (final c in old) {
        final p = s.prefOf(c.id);
        if (p.muteUntil == null) s.chatPrefs[c.id] = p.copyWith(muteUntil: -1);
      }
    });
    for (final c in old) {
      c.chat.muted = false;
    }
    await _saveConvs();
  }

  /// Mute state for the push service: conversation id to the mute's end (epoch ms), or -1 for
  /// until turned off. Expired mutes are left out.
  Map<String, int> pushMuteMap() {
    final now = _now().millisecondsSinceEpoch;
    return {
      for (final e in settings.chatPrefs.entries)
        if (e.value.muteUntil != null &&
            (e.value.muteUntil! < 0 || e.value.muteUntil! > now))
          e.key: e.value.muteUntil!,
    };
  }

  /// Fires when the mute map changes (a mute set, lifted, or synced from another device).
  Stream<void> get pushMuteChanged => _pushMuteChanges.stream;

  // ------------------------------------------------------------- delete

  /// Delete a chat for me. A request is declined at once (the existing decline). Any other chat
  /// waits [deleteUndoWindow] so Undo can take it back; then it is committed (see [commitDelete]).
  /// For a group this also leaves it.
  Future<void> deleteChat(String id) async {
    final c = _convs[id];
    if (c == null) return;
    if (c.state == ConversationState.invited) return decline(c);
    final earlier = pendingDelete;
    if (earlier != null && earlier.conversationId != id) {
      await commitDelete(earlier.conversationId);
    }
    _deleteTimer?.cancel();
    pendingDelete = PendingDelete(conversationId: id, at: _now());
    await _storeIntent(id);
    _deleteTimer = Timer(deleteUndoWindow, () {
      if (pendingDelete?.conversationId == id) unawaited(commitDelete(id));
    });
    notifyListeners();
  }

  /// Take back a chat that is waiting out its undo window. Does nothing once it has committed.
  void undoDeleteChat() {
    if (pendingDelete == null) return;
    _deleteTimer?.cancel();
    _deleteTimer = null;
    pendingDelete = null;
    unawaited(_clearIntent());
    notifyListeners();
  }

  /// Group: leave, then delete. Same undo window as [deleteChat].
  Future<void> leaveAndDeleteChat(String id) => deleteChat(id);

  /// Block the other person of a direct chat, then delete the chat.
  Future<void> blockAndDeleteChat(String conversationId) async {
    final c = _convs[conversationId];
    if (c == null) return;
    if (!c.isGroup) await blockUser(c.peer);
    await deleteChat(conversationId);
  }

  /// Commit a delete now (the undo timer calls this). Serialised with incoming events.
  Future<void> commitDelete(String id) =>
      _exclusive(() => _commitDeleteNow(id));

  Future<void> _commitDeleteNow(String id) async {
    final name = username;
    if (name == null) return;
    if (pendingDelete?.conversationId == id) {
      _deleteTimer?.cancel();
      _deleteTimer = null;
      pendingDelete = null;
      _notifyStateChange(mlsChanged: false);
    }
    await _clearIntent(id);
    final c = _convs[id];
    final leavingGroup = c != null &&
        c.isGroup &&
        c.state == ConversationState.joined &&
        !c.stale;
    if (leavingGroup) {
      try {
        await _send(c, ctl: 'sys', body: GroupStrings.sysLeft(name), data: {'e': 'left', 'u': name});
      } on ApiException catch (e, st) {
        // Could not send the leave notice: the group stays, and so does its history.
        onBackgroundError?.call(e, st);
        _notifyStateChange(mlsChanged: false);
        return;
      }
    }
    // The newest sequence number known: the local one, or the server's (which includes a leave line
    // this device has not read yet). Anything up to it is gone for good, even if it arrives later.
    final local = c?.lastSeq ?? 0;
    final remote = await _serverLastSeq(id);
    final upTo = local > remote ? local : remote;
    // Erase archive BEFORE calling api.leave, eliminating 403 loops after group departure.
    await _eraseArchiveFor(id, upTo, deleteAll: leavingGroup);
    if (leavingGroup) {
      try {
        await api.leave(c.id);
        _forgetConversation(c.id);
      } on ApiException catch (e, st) {
        onBackgroundError?.call(e, st);
        _notifyStateChange(mlsChanged: false);
        return;
      }
    }
    await updateSettings((s) {
      final p = s.prefOf(id);
      s.chatPrefs[id] = ChatPref(
        muteUntil: p.muteUntil,
        deletedUpTo: p.deletedUpTo > upTo ? p.deletedUpTo : upTo,
      );
    });
    await _enforceDeleted();
    await _deleteMessagesFor(name, id, pages: c?.messagePages);
    await _saveConvs();
    _notifyStateChange(mlsChanged: false);
  }

  Future<int> _serverLastSeq(String id) async {
    try {
      for (final d in await api.conversations()) {
        if (d.id == id) return d.lastSeq;
      }
    } on ApiException {
      // Offline: the local sequence number is all there is.
    }
    return 0;
  }

  /// Remove what this device holds of deleted chats: messages up to each chat's marker, their
  /// cached attachments and queued archive uploads. Safe to run again, and runs after every
  /// settings change (a delete made on another device arrives this way).
  Future<void> _enforceDeleted() async {
    var changed = false;
    for (final c in _convs.values.toList()) {
      final upTo = settings.prefOf(c.id).deletedUpTo;
      if (upTo <= 0) continue;
      if (!c.messagesLoaded) {
        final inflight = _loadingMessages[c.id];
        if (inflight != null) {
          await inflight;
        }
      }
      if (!c.messagesLoaded) {
        if (upTo >= c.lastSeq) {
          final name = username;
          final hadShards = c.messagePages.isNotEmpty || c.hasLegacyMessagesBlob;
          final hadUnread = c.unread > 0;
          final pagesToDelete = Set<int>.of(c.messagePages);
          if (name != null) {
            await _deleteMessagesFor(name, c.id, pages: pagesToDelete);
          }
          c.clearMessages();
          c.messagePages.clear();
          c.dirtyPages.clear();
          c.hasLegacyMessagesBlob = false;
          c.messagesLoaded = true;
          _dirtyMsgConvs.remove(c.id);
          final queued = _archiveQueue.any(
            (q) => q.conv == c.id && q.message.seq <= upTo,
          );
          _archiveQueue.removeWhere((q) => q.conv == c.id && q.message.seq <= upTo);
          final archiveTarget = upTo < c.archiveUntil ? upTo : c.archiveUntil;
          final archiveBehind = c.archiveSeq < archiveTarget;
          if (archiveBehind) c.archiveSeq = archiveTarget;
          if (hadShards || hadUnread || queued || archiveBehind) {
            changed = true;
          }
          continue;
        } else {
          await ensureMessagesLoaded(c.id);
        }
      }
      final gone = [
        for (final m in c.messages)
          if (m.seq <= upTo) m,
      ];
      final queued = _archiveQueue.any(
        (q) => q.conv == c.id && q.message.seq <= upTo,
      );
      // The archive import moves on past what is deleted (those entries would be dropped anyway).
      final archiveTarget = upTo < c.archiveUntil ? upTo : c.archiveUntil;
      final archiveBehind = c.archiveSeq < archiveTarget;
      if (gone.isEmpty && !queued && !archiveBehind) continue;
      for (final m in gone) {
        for (final a in m.attachments) {
          _forgetCachedBlob(a.id);
        }
        for (final p in m.previews) {
          if (p.image != null) _forgetCachedBlob(p.image!.id);
        }
      }
      c.dropMessagesUpTo(upTo);
      _archiveQueue.removeWhere((q) => q.conv == c.id && q.message.seq <= upTo);
      if (archiveBehind) c.archiveSeq = archiveTarget;
      if (c.messages.isEmpty) {
        final name = username;
        if (name != null) {
          await _deleteMessagesFor(name, c.id, pages: c.messagePages);
        }
        c.messagePages.clear();
        c.dirtyPages.clear();
        c.hasLegacyMessagesBlob = false;
      } else {
        await _saveMessages(c);
      }
      changed = true;
    }
    if (changed) {
      await _saveConvs();
      notifyListeners();
    }
  }

  /// Delete this account's archived copies of a chat up to [upTo] (or all rows when [deleteAll]).
  /// Transient failures are kept and retried on the next refresh (see [_retryArchiveErasures]);
  /// permanent 403/404 responses stop retrying so a departed chat never loops forever.
  Future<void> _eraseArchiveFor(String id, int upTo, {bool deleteAll = false}) async {
    try {
      if (deleteAll) {
        await api.deleteArchiveAll(id);
      } else {
        await _deleteArchiveUpTo(id, upTo);
      }
      await _forgetPendingArchiveErase(id);
    } on ApiException catch (e) {
      if (e.status == 403 || e.status == 404) {
        await _forgetPendingArchiveErase(id);
        return;
      }
      await _rememberPendingArchiveErase(id, upTo);
    } on Object {
      await _rememberPendingArchiveErase(id, upTo);
    }
  }

  Future<void> _deleteArchiveUpTo(String id, int upTo) async {
    final seqs = <int>[];
    var after = 0;
    while (true) {
      final batch = await api.archive(id, after);
      if (batch.isEmpty) break;
      for (final e in batch) {
        if (e.seq <= upTo) seqs.add(e.seq);
      }
      after = batch.last.seq;
      if (batch.length < 200 || after >= upTo) break;
    }
    for (var i = 0; i < seqs.length; i += 500) {
      await api.deleteArchive(
        id,
        seqs.sublist(i, i + 500 > seqs.length ? seqs.length : i + 500),
      );
    }
  }

  // The archive erasures that have not reached the server yet, by conversation id: sealed locally.
  Future<Map<String, int>> _pendingArchiveErases() async {
    final name = username;
    final key = _localKey;
    final raw = name == null || key == null
        ? null
        : await store.getBytes('archive_erase.$name');
    if (raw == null) return {};
    try {
      final j = jsonDecode(
        utf8.decode(core.vaultOpen(key!, 'archerase:$name', raw)),
      ) as Map<String, dynamic>;
      return {
        for (final e in j.entries)
          if (e.value is int) e.key: e.value as int,
      };
    } on CoreException {
      return {};
    }
  }

  Future<void> _savePendingArchiveErases(Map<String, int> m) async {
    final name = username;
    final key = _localKey;
    if (name == null || key == null) return;
    if (m.isEmpty) {
      await store.delete('archive_erase.$name');
      return;
    }
    await store.putBytes(
      'archive_erase.$name',
      core.vaultSeal(
        key,
        'archerase:$name',
        Uint8List.fromList(utf8.encode(jsonEncode(m))),
      ),
    );
  }

  Future<void> _rememberPendingArchiveErase(String id, int upTo) async {
    final m = await _pendingArchiveErases();
    if (upTo > (m[id] ?? 0)) m[id] = upTo;
    await _savePendingArchiveErases(m);
  }

  Future<void> _forgetPendingArchiveErase(String id) async {
    final m = await _pendingArchiveErases();
    if (m.remove(id) != null) await _savePendingArchiveErases(m);
  }

  /// Run the archive erasures that failed before. Called from the refresh, inside the queue.
  Future<void> _retryArchiveErasures() async {
    for (final e in (await _pendingArchiveErases()).entries.toList()) {
      await _eraseArchiveFor(e.key, e.value);
    }
  }

  // The delete intent of an undo window that has not committed yet. Sealed, so a restart still
  // commits it (see _refresh).

  Future<void> _storeIntent(String id) async {
    final name = username;
    final key = _localKey;
    if (name == null || key == null) return;
    await store.putBytes(
      'pending_delete.$name',
      core.vaultSeal(
        key,
        'pendingdel:$name',
        Uint8List.fromList(utf8.encode(id)),
      ),
    );
  }

  Future<String?> _readIntent() async {
    final name = username;
    final key = _localKey;
    final raw = name == null || key == null
        ? null
        : await store.getBytes('pending_delete.$name');
    if (raw == null) return null;
    try {
      return utf8.decode(core.vaultOpen(key!, 'pendingdel:$name', raw));
    } on CoreException {
      return null;
    }
  }

  /// Forget the intent (only when it is for [id], if given).
  Future<void> _clearIntent([String? id]) async {
    final name = username;
    if (name == null) return;
    if (id != null && await _readIntent() != id) return;
    await store.delete('pending_delete.$name');
  }
}
