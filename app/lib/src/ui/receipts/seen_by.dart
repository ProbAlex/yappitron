import 'package:material_ui/material_ui.dart';

import '../../state/models.dart';
import '../../state/receipt_policy.dart';
import '../strings/receipts.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';

/// In a group, under my latest message: "Seen by 2 of 4" (or "Delivered to 3 of 4" while nobody
/// has read it). Tap for the list of who has it. Shows nothing elsewhere.
class SeenBySummary extends StatelessWidget {
  const SeenBySummary({
    super.key,
    required this.conversation,
    required this.message,
  });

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
    if (r.read.isNotEmpty) {
      text = ReceiptStrings.seenBy(r.read.length, r.total);
    } else if (r.delivered.isNotEmpty) {
      text = ReceiptStrings.deliveredTo(r.delivered.length, r.total);
    } else {
      return const SizedBox.shrink();
    }
    return Align(
      alignment: Alignment.centerRight,
      child: TextButton(
        onPressed: () => showSeenBySheet(context, conversation, message),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: context.yap.textMuted),
        ),
      ),
    );
  }
}

/// Who has the message: read, delivered, not yet.
Future<void> showSeenBySheet(
  BuildContext context,
  Conversation c,
  ChatMessage m,
) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (_) => SafeArea(
      child: SeenBySheet(conversation: c, message: m),
    ),
  );
}

class SeenBySheet extends StatelessWidget {
  const SeenBySheet({
    super.key,
    required this.conversation,
    required this.message,
  });

  final Conversation conversation;
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final r = groupReceiptsFor(conversation, message);
    final theme = Theme.of(context);
    final colors = context.yap;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(
        YapSpace.lg,
        0,
        YapSpace.lg,
        YapSpace.lg,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: YapSpace.sm),
          child: Text(
            ReceiptStrings.sheetTitle,
            style: theme.textTheme.titleMedium,
          ),
        ),
        for (final (heading, names) in [
          (ReceiptStrings.readHeading, r.read),
          (ReceiptStrings.deliveredHeading, r.delivered),
          (ReceiptStrings.pendingHeading, r.pending),
        ])
          if (names.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(
                top: YapSpace.md,
                bottom: YapSpace.xs,
              ),
              child: Text(
                heading,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.textMuted,
                ),
              ),
            ),
            for (final name in names)
              ListTile(
                minTileHeight: 48,
                contentPadding: EdgeInsets.zero,
                leading: YapAvatar(name: name, size: YapAvatar.small),
                title: Text(name),
              ),
          ],
      ],
    );
  }
}
