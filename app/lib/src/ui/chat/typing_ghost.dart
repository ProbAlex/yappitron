// Someone else's live typing, at the bottom of the chat: the ghost bubble in preview mode (their
// words, with a glowing caret) and three dots in indicator mode. See docs/DESIGN_SYSTEM.md.

import 'package:material_ui/material_ui.dart';

import '../strings/groups.dart';
import '../theme/bubble_cluster.dart';
import '../theme/ghost_bubble.dart';
import '../theme/theme.dart';
import 'chat_timeline.dart';

class TyperRow extends StatelessWidget {
  const TyperRow({super.key, required this.entry});

  final TyperEntry entry;

  @override
  Widget build(BuildContext context) {
    final name = entry.name;
    final content = entry.indicator
        ? GhostDots(
            position: BubblePosition.single,
            semanticsLabel: GroupStrings.indicatorTyping(name),
          )
        : GhostBubble(
            text: entry.text,
            position: BubblePosition.single,
            semanticsLabel: GroupStrings.typingDraft(name, entry.text),
          );
    return Padding(
      padding: const EdgeInsets.only(top: YapSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (entry.showName)
            Padding(
              padding: const EdgeInsets.only(
                left: YapSpace.xs,
                bottom: YapSpace.xxs,
              ),
              child: Text(
                name,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: memberColorFor(context.yap, name),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          content,
        ],
      ),
    );
  }
}
