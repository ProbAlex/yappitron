import 'package:material_ui/material_ui.dart';

import '../../state/models.dart';
import '../../state/receipt_policy.dart';
import '../strings/receipts.dart';
import '../theme/theme.dart';

/// The delivery state of one of my messages in a 1:1 chat: one tick (sent), two ticks
/// (delivered), two ticks in the accent colour (read). Shows nothing for other messages and in
/// groups (see [SeenBySummary]).
class ReceiptTicks extends StatelessWidget {
  const ReceiptTicks({
    super.key,
    required this.conversation,
    required this.message,
  });

  final Conversation conversation;
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    if (!message.mine || message.ctl != null || conversation.isGroup) {
      return const SizedBox.shrink();
    }
    final colors = context.yap;
    final status = receiptOf(conversation, message);
    final (icon, label, color) = switch (status) {
      MessageReceipt.sent => (
        Icons.done,
        ReceiptStrings.sent,
        colors.textMuted,
      ),
      MessageReceipt.delivered => (
        Icons.done_all,
        ReceiptStrings.delivered,
        colors.textMuted,
      ),
      MessageReceipt.read => (
        Icons.done_all,
        ReceiptStrings.read,
        colors.accent,
      ),
    };
    return Semantics(
      label: label,
      container: true,
      child: Padding(
        padding: const EdgeInsets.only(left: YapSpace.xs),
        child: ExcludeSemantics(child: Icon(icon, size: 16, color: color)),
      ),
    );
  }
}
