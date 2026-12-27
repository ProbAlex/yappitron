// The rows of a chat, worked out from its messages: which ones share a run, where the day chips and
// the "new messages" divider go, and who is typing. Plain Dart, so the rules are tested without
// pumping a widget.

import '../../state/models.dart';
import '../strings/chat.dart';
import '../theme/bubble_cluster.dart';

/// Messages from one person closer together than this stay in one run of bubbles.
const Duration bubbleRunGap = Duration(minutes: 3);

bool sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// A message that is shown as a bubble (not a control message, not a system line).
bool isOrdinary(ChatMessage m) => m.ctl == null && !m.isSystem;

/// Whether [b] continues the run [a] is in: the same person (or me), both ordinary, the same day and
/// no more than [bubbleRunGap] apart.
bool continuesRun(ChatMessage a, ChatMessage b) {
  if (!isOrdinary(a) || !isOrdinary(b)) return false;
  if (a.mine != b.mine) return false;
  if (!a.mine && a.sender != b.sender) return false;
  if (!sameDay(a.time, b.time)) return false;
  return b.time.difference(a.time).abs() <= bubbleRunGap;
}

/// Where [visible][i] sits in its run.
BubblePosition runPosition(List<ChatMessage> visible, int i) {
  final before = i > 0 && continuesRun(visible[i - 1], visible[i]);
  final after =
      i + 1 < visible.length && continuesRun(visible[i], visible[i + 1]);
  return BubbleCluster.positionFor(sameAsPrevious: before, sameAsNext: after);
}

/// The sequence number of the first message the person has not read: the [unread]th incoming
/// message counting back from the newest. Null when nothing is unread.
int? firstUnreadSeq(List<ChatMessage> visible, int unread) {
  if (unread <= 0) return null;
  var seen = 0;
  int? oldest;
  for (var i = visible.length - 1; i >= 0; i--) {
    final m = visible[i];
    if (m.mine || !isOrdinary(m)) continue;
    seen++;
    oldest = m.seq;
    if (seen == unread) return m.seq;
  }
  return oldest;
}

/// The messages that are shown: ordinary messages and system lines, without the ones from people
/// this account has blocked.
List<ChatMessage> visibleMessages(
  List<ChatMessage> all,
  bool Function(ChatMessage) hidden,
) => [
  for (final m in all)
    if ((isOrdinary(m) || m.isSystem) && !hidden(m)) m,
];

/// One row of the chat, in time order.
sealed class TimelineEntry {
  const TimelineEntry();
}

/// A day chip: "Today", "Yesterday", a weekday or a date.
class DayEntry extends TimelineEntry {
  const DayEntry(this.label, this.day);
  final String label;
  final DateTime day;
}

/// The "N new messages" divider, just above the first unread message.
class UnreadEntry extends TimelineEntry {
  const UnreadEntry(this.count);
  final int count;
}

/// A bubble (or a deleted line) for one message.
class MessageEntry extends TimelineEntry {
  const MessageEntry({
    required this.message,
    required this.position,
    required this.showName,
    required this.showAvatar,
    required this.lastInRun,
  });
  final ChatMessage message;
  final BubblePosition position;

  /// Groups: the sender's name above the first bubble of a run from someone else.
  final bool showName;

  /// Groups: the small avatar beside the last bubble of a run from someone else.
  final bool showAvatar;

  /// The bubble that ends its run: it carries the time and the receipt.
  final bool lastInRun;
}

/// A system line ("ana added bo"), a quiet caption.
class SystemEntry extends TimelineEntry {
  const SystemEntry(this.message);
  final ChatMessage message;
}

/// Someone else's live typing, shown before it is sent.
class TyperEntry extends TimelineEntry {
  const TyperEntry({
    required this.name,
    required this.text,
    required this.indicator,
    required this.showName,
  });
  final String name;

  /// Empty when [indicator] is true.
  final String text;
  final bool indicator;
  final bool showName;
}

/// A message that could not be sent, kept on this screen so it can be retried.
class FailedEntry extends TimelineEntry {
  const FailedEntry(this.id, this.text, {this.localId, this.error});
  final int id;
  final String text;
  final String? localId;
  final String? error;
}

/// The entries for a chat, oldest first. [dayLabel] names a day for its chip.
List<TimelineEntry> buildTimeline({
  required List<ChatMessage> visible,
  required bool isGroup,
  required int? firstUnread,
  required int unread,
  required List<TyperEntry> typers,
  required List<FailedEntry> failed,
  required String Function(DateTime day) dayLabel,
  List<ChatMessage> pending = const [],
}) {
  final out = <TimelineEntry>[];
  final sendingPending = <ChatMessage>[];
  final failedPending = <FailedEntry>[];
  for (final p in pending) {
    if (p.sendStatus == MessageSendStatus.failed) {
      failedPending.add(
        FailedEntry(p.seq, p.text, localId: p.localId, error: p.sendError),
      );
    } else {
      sendingPending.add(p);
    }
  }
  final all = sendingPending.isEmpty ? visible : [...visible, ...sendingPending];
  for (var i = 0; i < all.length; i++) {
    final m = all[i];
    final prev = i > 0 ? all[i - 1] : null;
    if (prev == null || !sameDay(prev.time, m.time)) {
      out.add(DayEntry(dayLabel(m.time), m.time));
    }
    if (firstUnread != null && m.seq == firstUnread) {
      out.add(UnreadEntry(unread));
    }
    if (m.isSystem) {
      out.add(SystemEntry(m));
      continue;
    }
    final before = i > 0 && continuesRun(all[i - 1], m);
    final after = i + 1 < all.length && continuesRun(m, all[i + 1]);
    out.add(
      MessageEntry(
        message: m,
        position: runPosition(all, i),
        showName: isGroup && !m.mine && !before,
        showAvatar: isGroup && !m.mine && !after,
        lastInRun: !after,
      ),
    );
  }
  out.addAll(failed);
  out.addAll(failedPending);
  out.addAll(typers);
  return out;
}

/// Reactions grouped by emoji, with how many people chose each.
Map<String, int> reactionCounts(Map<String, String> reactions) {
  final counts = <String, int>{};
  for (final e in reactions.values) {
    counts[e] = (counts[e] ?? 0) + 1;
  }
  return counts;
}

/// The one line that stands for a message in a quote: its text, or "Photo" for a picture without
/// text. Empty when there is nothing to show.
String quoteLine(ChatMessage m) {
  if (m.retracted) return ChatStrings.deleted;
  if (m.text.isNotEmpty) return m.text.replaceAll('\n', ' ');
  if (m.attachments.isNotEmpty &&
      m.attachments.every((a) => a.kind == AttachmentKind.image)) {
    return ChatStrings.photo;
  }
  return m.summary;
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// The day chip for [day], as seen on [now]: "Today", "Yesterday", a weekday within the last week,
/// or the date (with the year when it is not this year).
String dayLabelFor(DateTime day, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final d = DateTime(day.year, day.month, day.day);
  final ago = today.difference(d).inDays;
  if (ago == 0) return ChatStrings.today;
  if (ago == 1) return ChatStrings.yesterday;
  if (ago > 1 && ago < 7) return ChatStrings.weekdays[day.weekday - 1];
  final year = day.year == now.year ? '' : ', ${day.year}';
  return '${_months[day.month - 1]} ${day.day}$year';
}
