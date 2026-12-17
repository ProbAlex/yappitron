// What a chat row says: its preview line, its time and whether a search matches it. Pure functions,
// so the list and the tests share them. Copy comes from strings/home.dart and strings/chat.dart.

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../groups/group_text.dart';
import '../strings/chat.dart';
import '../strings/home.dart';

/// The preview under a chat's name.
class ChatPreview {
  const ChatPreview({required this.text, this.typing = false});

  /// The line itself ("You: hi", "Photo", "typing...").
  final String text;

  /// Someone is typing: the line takes the accent colour and the dots show.
  final bool typing;
}

/// The newest message a person may see, as a row preview line.
String messageLine(ChatMessage m) {
  if (m.retracted) return ChatStrings.deleted;
  if (m.text.isNotEmpty || m.isSystem) return m.text;
  if (m.attachments.isEmpty) return '';
  final a = m.attachments.first;
  final what = switch (a.kind) {
    AttachmentKind.image => HomeStrings.photo,
    AttachmentKind.video => HomeStrings.video,
    // Voice messages are sent as audio. Other audio is shown the same way until they are told apart.
    AttachmentKind.audio => HomeStrings.voiceMessage,
    AttachmentKind.file => a.name,
  };
  return m.attachments.length > 1 ? '$what +${m.attachments.length - 1}' : what;
}

/// The preview for [c]: typing first, then requests and declined chats, then the newest message
/// that is not hidden for a blocked sender.
ChatPreview chatPreview(Conversation c, {Set<String> blocked = const {}}) {
  if (c.typers.isNotEmpty) {
    if (c.isGroup) {
      return ChatPreview(text: typingSummary(c.typingNames)!, typing: true);
    }
    final draft = c.liveDraft;
    if (draft != null) {
      return ChatPreview(text: draft, typing: true);
    }
    return const ChatPreview(text: HomeStrings.typingIndicator, typing: true);
  }
  if (c.state == ConversationState.declined) {
    return const ChatPreview(text: HomeStrings.declined);
  }
  final last = lastVisibleMessage(c, blocked: blocked);
  if (last == null) {
    return ChatPreview(
      text: c.stale ? HomeStrings.readOnly : HomeStrings.noMessagesYet,
    );
  }
  if (c.isGroup && !last.mine && last.sender.isNotEmpty && !last.isSystem) {
    return ChatPreview(text: '${last.sender}: ${messageLine(last)}');
  }
  if (last.mine && !last.isSystem) {
    return ChatPreview(text: '${HomeStrings.you}${messageLine(last)}');
  }
  return ChatPreview(text: messageLine(last));
}

/// The time on a row: the clock for today, "Yesterday", a weekday within the last week, then the
/// date (with the year when it is not this year).
String listTime(DateTime t, DateTime now) {
  String two(int n) => n.toString().padLeft(2, '0');
  final day = DateTime(t.year, t.month, t.day);
  final today = DateTime(now.year, now.month, now.day);
  final days = today.difference(day).inDays;
  if (days == 0) return '${two(t.hour)}:${two(t.minute)}';
  if (days == 1) return HomeStrings.yesterday;
  if (days > 1 && days < 7) return HomeStrings.weekdays[t.weekday - 1];
  final month = HomeStrings.months[t.month - 1];
  return t.year == now.year ? '$month ${t.day}' : '$month ${t.day} ${t.year}';
}

/// Whether [c] matches a search: its name, or the text of its newest visible message.
bool matchesSearch(
  Conversation c,
  String query, {
  Set<String> blocked = const {},
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  if (c.title.toLowerCase().contains(q)) return true;
  final last = lastVisibleMessage(c, blocked: blocked);
  return last != null && messageLine(last).toLowerCase().contains(q);
}
