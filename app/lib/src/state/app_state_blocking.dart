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
    notifyListeners();
  }

  /// Block [input]. They are not told. The server also declines a request waiting from them, and
  /// the same happens here.
  Future<void> blockUser(String input) async {
    final name = _canonical(input);
    if (name == username) throw ApiException(0, 'You cannot block yourself');
    await api.block(name);
    for (final c
        in _convs.values
            .where(
              (c) => c.peer == name && c.state == ConversationState.invited,
            )
            .toList()) {
      _convs.remove(c.id);
      await store.delete('msgs.$username.${c.id}');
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
