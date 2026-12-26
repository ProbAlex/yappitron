import 'package:material_ui/material_ui.dart';

import '../../state/models.dart';
import '../../state/receipt_policy.dart';
import '../strings/receipts.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import '../theme/yap_sheet.dart';

/// In a group, under my latest message: "Seen by 2 of 4" (or "Delivered to 3 of 4" while nobody
/// has read it), with the small eye that says who has it. Tap for the list of who has it. Shows
/// nothing elsewhere.
class SeenBySummary extends StatelessWidget {
  const SeenBySummary({super.key, required this.conversation, required this.message});

  final Conversation conversation;
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    if (!conversation.isGroup || !message.mine || message.ctl != null) {
      return const SizedBox.shrink();
    }
    if (!isLatestOwnMessage(conversation, message)) {
      return const SizedBox.shrink();
    }
    final r = groupReceiptsFor(conversation, message);
    if (r.total == 0) return const SizedBox.shrink();
    final String text;
    final bool seen;
    if (r.read.isNotEmpty) {
      text = ReceiptStrings.seenBy(r.read.length, r.total);
      seen = true;
    } else if (r.delivered.isNotEmpty) {
      text = ReceiptStrings.deliveredTo(r.delivered.length, r.total);
      seen = false;
    } else {
      return const SizedBox.shrink();
    }
    final c = context.yap;
    final tint = seen ? c.accent : c.textMuted;
    return Align(
      alignment: Alignment.centerRight,
      child: TextButton.icon(
        onPressed: () => showSeenBySheet(context, conversation, message),
        icon: Icon(seen ? Icons.visibility_outlined : Icons.done_all, size: 14, color: tint),
        label: Text(text, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: c.textMuted)),
      ),
    );
  }
}

/// Who has the message: read, delivered, not yet. Opens on the app's sheet (a bottom sheet on a
/// phone, a centred panel on a wide window).
Future<void> showSeenBySheet(BuildContext context, Conversation c, ChatMessage m) {
  return YapSheet.show<void>(
    context,
    builder: (_) => SeenBySheet(conversation: c, message: m),
  );
}

class SeenBySheet extends StatelessWidget {
  const SeenBySheet({super.key, required this.conversation, required this.message});

  final Conversation conversation;
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final r = groupReceiptsFor(conversation, message);
    final theme = Theme.of(context);
    final colors = context.yap;
    final wide = YapSheet.isWide(context);
    // Scrolls when a large group does not fit a phone's sheet.
    return SingleChildScrollView(
      padding: wide ? EdgeInsets.zero : const EdgeInsets.all(YapSpace.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: YapSpace.sm),
            child: Text(ReceiptStrings.sheetTitle, style: theme.textTheme.titleMedium),
          ),
          for (final (heading, names) in [
            (ReceiptStrings.readHeading, r.read),
            (ReceiptStrings.deliveredHeading, r.delivered),
            (ReceiptStrings.pendingHeading, r.pending),
          ])
            if (names.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(top: YapSpace.md, bottom: YapSpace.xs),
                child: Text(heading, style: theme.textTheme.labelMedium?.copyWith(color: colors.textMuted)),
              ),
              for (final name in names)
                Semantics(
                  container: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: YapSpace.xs),
                    child: Row(
                      children: [
                        YapAvatar(name: name, size: YapAvatar.small),
                        const SizedBox(width: YapSpace.sm),
                        Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ],
                    ),
                  ),
                ),
            ],
        ],
      ),
    );
  }
}
