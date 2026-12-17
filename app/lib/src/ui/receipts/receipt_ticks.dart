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
    this.onBubble = false,
  });

  final Conversation conversation;
  final ChatMessage message;

  /// Drawn on one of my own bubbles (deep accent): ticks use the bubble's own text colour.
  final bool onBubble;

  @override
  Widget build(BuildContext context) {
    if (!message.mine || message.ctl != null || conversation.isGroup) {
      return const SizedBox.shrink();
    }
    final colors = context.yap;
    final status = receiptOf(conversation, message);
    final dim = onBubble ? colors.onBubbleMine.withValues(alpha: 0.7) : colors.textMuted;
    final seen = onBubble ? colors.onBubbleMine : colors.accent;
    final (icon, label, color) = switch (status) {
      MessageReceipt.sent => (Icons.done, ReceiptStrings.sent, dim),
      MessageReceipt.delivered => (Icons.done_all, ReceiptStrings.delivered, dim),
      MessageReceipt.read => (Icons.done_all, ReceiptStrings.read, seen),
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
