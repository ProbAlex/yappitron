import '../../state/models.dart';
import '../strings/groups.dart';

/// "ana is typing", "ana and bo are typing", "ana, bo and cy are typing", or null for nobody.
String? typingSummary(List<String> names) {
  switch (names.length) {
    case 0:
      return null;
    case 1:
      return GroupStrings.typingOne(names[0]);
    case 2:
      return GroupStrings.typingTwo(names[0], names[1]);
    case 3:
      return GroupStrings.typingThree(names[0], names[1], names[2]);
    default:
      return GroupStrings.typingMany(names[0], names[1], names.length - 2);
  }
}

/// The last line of a chat for the list: "You: text", "ana: text", or a system line as it is.
String lastLine({required ChatMessage? last, required String? senderName}) {
  if (last == null) return GroupStrings.noMessagesYet;
  if (last.isSystem) return last.text;
  final who = last.mine ? GroupStrings.you : (senderName ?? '');
  final body = last.summary;
  return who.isEmpty ? body : '$who: $body';
}

/// Whether a message starts a run of messages from one person (so its name is shown), and
/// whether it ends one (so its avatar is shown). System lines and own messages break runs.
({bool showName, bool showAvatar}) runEdges(List<ChatMessage> messages, int index) {
  final m = messages[index];
  if (m.mine || m.isSystem) return (showName: false, showAvatar: false);
  final older = index > 0 ? messages[index - 1] : null;
  final newer = index + 1 < messages.length ? messages[index + 1] : null;
  bool same(ChatMessage? other) => other != null && !other.mine && !other.isSystem && other.sender == m.sender;
  return (showName: !same(older), showAvatar: !same(newer));
}
