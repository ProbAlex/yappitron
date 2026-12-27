// Blocks: the server keeps the list; this device keeps a copy, hides what a blocked person sent in
// shared chats (kept, reversible), and drops their calls. Part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppBlocking on YapApp {
  bool isBlocked(String input) => blockedUsernames.contains(input.trim().toLowerCase());

  /// Messages from a blocked person are kept but not shown, counted or used for previews.
  bool isHiddenFromBlocked(ChatMessage m) =>
      isSenderBlocked(m, blockedUsernames);

  /// Load the server's list (at sign-in and on each refresh).
  Future<void> refreshBlocks() async {
    blockedUsernames = (await api.blocks()).toSet();
    _notifyStateChange(mlsChanged: false);
  }

  /// Block [input]. They are not told. Optimistically hides their messages and dismisses any
  /// active incoming call from them immediately, rolling back if the server request fails.
  Future<void> blockUser(String input) async {
    final name = _canonical(input);
    if (name == username) throw ApiException(0, 'You cannot block yourself');
    final alreadyBlocked = blockedUsernames.contains(name);
    blockedUsernames = {...blockedUsernames, name};
    var dismissedRing = false;
    for (final c in _convs.values) {
      if (c.incomingCall?.from.toLowerCase() == name) {
        final nativeUuid = c.incomingCall?.nativeUuid;
        calls.ringTimers[c.id]?.cancel();
        calls.ringTimers.remove(c.id);
        c.incomingCall = null;
        dismissedRing = true;
        if (nativeUuid != null) {
          unawaited(calls.nativeBridge.dismissIncomingCall(uuid: nativeUuid));
        }
      }
    }
    if (dismissedRing) _syncRingtoneState();
    _notifyStateChange(mlsChanged: false, forceCall: dismissedRing);
    try {
      await api.block(name);
    } catch (_) {
      if (!alreadyBlocked) {
        blockedUsernames = {...blockedUsernames}..remove(name);
        _notifyStateChange(mlsChanged: false);
      }
      rethrow;
    }
    for (final c
        in _convs.values
            .where(
              (c) => c.peer == name && c.state == ConversationState.invited,
            )
            .toList()) {
      _convs.remove(c.id);
      final me = username;
      if (me != null) await _deleteMessagesFor(me, c.id, pages: c.messagePages);
    }
    await _saveConvs();
    await refreshBlocks();
  }

  Future<void> unblockUser(String input) async {
    await api.unblock(_canonical(input));
    await refreshBlocks();
  }

  /// The settings screen's names for the same actions.
  Future<void> block(String input) => blockUser(input);
  Future<void> unblock(String input) => unblockUser(input);
}
