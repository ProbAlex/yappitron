// The real [NewMessageActions]: the app state behind the "New message" sheet.

import '../../state/app_state.dart';
import '../../state/models.dart';
import 'new_message_model.dart';

class YapNewMessageActions implements NewMessageActions {
  YapNewMessageActions(this.app);

  final YapApp app;

  @override
  String? get me => app.username;

  @override
  List<Conversation> get chats => app.chatList;

  @override
  bool isBlocked(String name) => app.isBlocked(name);

  @override
  Future<String?> lookup(String name, {required bool forGroup}) =>
      app.lookupUser(name, forGroup: forGroup);

  @override
  String? existingDirectId(String peer) {
    for (final c in app.chatList) {
      if (!c.isGroup && c.peer == peer) return c.id;
    }
    return null;
  }

  @override
  Future<String> startDirect(String peer) => app.startConversation(peer);

  @override
  Future<String> startGroup(List<String> peers, String title) =>
      app.startGroup(peers, title);

  @override
  Future<void> sendText(String conversationId, String text) async {
    final c = app.conversation(conversationId);
    if (c == null) {
      throw StateError('the new conversation is not on this device');
    }
    await app.send(c, text);
  }
}
