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
    _saveConvs();
    notifyListeners();
  }

  /// Start a conversation with [peerInput]; returns its id.
  Future<String> startConversation(String peerInput) async {
    final peer = _canonical(peerInput);
    if (peer == username) throw ApiException(0, 'You cannot start a chat with yourself');
    if (_convs.values.any((c) => !c.isGroup && c.peer == peer && c.state != ConversationState.declined && !c.stale)) {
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
    notifyListeners();
    return id;
  }

  Future<void> accept(Conversation c) async {
    await api.accept(c.id);
    c.state = ConversationState.joined;
    await _saveConvs();
    notifyListeners();
    scheduleReceipts(c);
  }

  Future<void> decline(Conversation c) async {
    await api.decline(c.id);
    _convs.remove(c.id);
    await store.delete('msgs.$username.${c.id}');
    await _saveConvs();
    notifyListeners();
  }

  Future<void> send(Conversation c, String text) async {
    final body = text.trim();
    if (body.isEmpty) return;
    _checkCanSend(c);
    await _post(c, body, const [], await _previewsFor(c, body));
  }
}
