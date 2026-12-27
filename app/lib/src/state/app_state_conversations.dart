// Starting, accepting and sending in conversations: part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppConversations on YapApp {
  // --------------------------------------------------------- conversations

  void markRead(Conversation c) {
    // Opening a chat is what reads it, even when nothing is unread (see app_state_receipts.dart).
    scheduleReceipts(c);
    if (settings.prefOf(c.id).markedUnread) unawaited(clearMarkedUnread(c.id));
    if (c.unread == 0) return;
    c.unread = 0;
    _scheduleSave(convs: true);
    _notifyStateChange(mlsChanged: false);
  }

  /// Finds an existing non-declined, non-stale 1:1 conversation with [peerInput], including chats
  /// previously deleted locally, so deleting a 1:1 chat never permanently blocks messaging them again.
  String? findExistingDirectId(String peerInput) {
    final peer = peerInput.trim().toLowerCase();
    if (peer.isEmpty) return null;
    for (final c in _convs.values) {
      if (!c.isGroup &&
          c.peer.toLowerCase() == peer &&
          c.state != ConversationState.declined &&
          !c.stale) {
        return c.id;
      }
    }
    return null;
  }

  /// Start a conversation with [peerInput]; returns its id.
  Future<String> startConversation(String peerInput) => _exclusive(() async {
    final peer = _canonical(peerInput);
    if (peer == username) throw ApiException(0, 'You cannot start a chat with yourself');
    final existingId = findExistingDirectId(peer);
    if (existingId != null) {
      final existing = _convs[existingId]!;
      // Re-opening a previously deleted 1:1 chat reuses its active MLS group seamlessly.
      if (isChatDeleted(existing, settings.prefOf(existing.id), blocked: blockedUsernames)) {
        return existingId;
      }
      throw ApiException(0, 'You already have a conversation with $peer');
    }
    final theirs = await api.takeKeyPackages(peer);
    if (theirs.isEmpty) {
      throw ApiException(409, '$peer has no device ready yet. Ask them to open the app first.');
    }
    final mine = await api.takeKeyPackages(username!);
    final id = newUuid();
    final gid = uuidBytes(id);
    core.convCreate(_device!, gid);
    final added = core.convAddMembers(_device!, gid, [for (final d in [...theirs, ...mine]) d.keyPackage]);
    await _saveDevice();
    await api.createConversation(
      id: id,
      member: peer,
      welcome: added.welcome,
      recipients: [for (final d in [...theirs, ...mine]) d.deviceId],
    );
    _convs[id] = Conversation(id: id, peer: peer, state: ConversationState.joined);
    await _saveConvs();
    _notifyStateChange(mlsChanged: false);
    return id;
  });

  Future<void> accept(Conversation c) async {
    await api.accept(c.id);
    c.state = ConversationState.joined;
    final me = username;
    if (me != null) _setMember(c, me, 'joined');
    c.touch();
    await _saveConvs();
    _notifyStateChange(mlsChanged: false);
    scheduleReceipts(c);
    unawaited(_shareOwnAvatarTo(c));
  }

  Future<void> decline(Conversation c) async {
    await api.decline(c.id);
    _convs.remove(c.id);
    final name = username;
    if (name != null) await _deleteMessagesFor(name, c.id, pages: c.messagePages);
    await _saveConvs();
    _notifyStateChange(mlsChanged: false);
  }

  Future<void> send(Conversation c, String text) => sendMessage(c, text);
}
