// Message list pieces for group chats: a sender's name and avatar, system lines, and the live
// typing rows (one per person typing).

import 'package:material_ui/material_ui.dart';

import '../../state/models.dart';
import '../strings/groups.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';

/// A line in the middle of the chat: "ana added bo". Quiet, centred.
class SystemLine extends StatelessWidget {
  const SystemLine({super.key, required this.text, this.time});
  final String text;
  final String? time;

  @override
  Widget build(BuildContext context) {
    final muted = context.yap.textMuted;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: YapSpace.sm),
      child: Semantics(
        label: text,
        child: Text(text, textAlign: TextAlign.center, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: muted)),
      ),
    );
  }
}

/// Wraps a bubble in a group chat: the sender's name above the first of a run (in their colour),
/// and their small avatar beside the last one.
/// Width the avatar column takes in front of a message from someone else.
const double groupAvatarSlot = YapAvatar.small + YapSpace.sm;

class GroupMessageFrame extends StatelessWidget {
  const GroupMessageFrame({
    super.key,
    required this.sender,
    required this.showName,
    required this.showAvatar,
    required this.mine,
    required this.child,
  });
  final String sender;
  final bool showName;
  final bool showAvatar;
  final bool mine;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    const avatarSlot = groupAvatarSlot;
    return Padding(
      padding: EdgeInsets.only(top: showName ? YapSpace.sm : 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!mine)
            SizedBox(
              width: avatarSlot,
              child: showAvatar
                  ? Padding(
                      padding: const EdgeInsets.only(right: YapSpace.sm),
                      child: YapAvatar(name: sender, size: YapAvatar.small),
                    )
                  : null,
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (showName && !mine)
                  Padding(
                    padding: const EdgeInsets.only(left: YapSpace.xs, bottom: YapSpace.xxs),
                    child: Text(
                      sender,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: memberColorFor(colors, sender),
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ),
                child,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One person who is typing right now. With a draft (preview) it shows the text as it is typed;
/// with only an indicator it shows "ana is typing…" and three dots.
class TypingRow extends StatelessWidget {
  const TypingRow({super.key, required this.name, required this.draft, this.showName = false});
  final String name;
  final LiveDraft draft;

  /// Group chats name the person above the bubble; a direct chat does not need to.
  final bool showName;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final scheme = Theme.of(context).colorScheme;
    if (draft.indicator) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Semantics(
          label: GroupStrings.indicatorTyping(name),
          liveRegion: true,
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: YapSpace.xxs),
            padding: const EdgeInsets.symmetric(horizontal: YapSpace.md, vertical: YapSpace.sm),
            decoration: BoxDecoration(
              color: colors.bubbleTheirs,
              borderRadius: BorderRadius.circular(YapRadius.bubble),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ExcludeSemantics(child: Text(GroupStrings.indicatorTyping(name), style: TextStyle(color: colors.onBubbleTheirs))),
                const SizedBox(width: YapSpace.sm),
                ExcludeSemantics(child: TypingDots(color: colors.textMuted)),
              ],
            ),
          ),
        ),
      );
    }
    final bubble = Semantics(
      label: GroupStrings.typingDraft(name, draft.text),
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: YapSpace.xxs),
        padding: const EdgeInsets.symmetric(horizontal: YapSpace.md, vertical: YapSpace.sm),
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.75),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(YapRadius.bubble),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.6)),
        ),
        // The cursor is drawn, not a glyph: a special character would make the web build fetch a
        // fallback font just to render it.
        child: Text.rich(TextSpan(children: [
          TextSpan(text: draft.text, style: TextStyle(color: colors.text.withValues(alpha: 0.8))),
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Container(margin: const EdgeInsets.only(left: 3), width: 2, height: 16, color: scheme.primary),
          ),
        ])),
      ),
    );
    if (!showName) return Align(alignment: Alignment.centerLeft, child: bubble);
    return Padding(
      padding: const EdgeInsets.only(top: YapSpace.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          // Excluded: the row's label already says who is typing (the avatar would merge into it).
          SizedBox(
            width: YapAvatar.small + YapSpace.sm,
            child: ExcludeSemantics(child: YapAvatar(name: name, size: YapAvatar.small)),
          ),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: YapSpace.xs, bottom: YapSpace.xxs),
                  child: Text(name,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(color: memberColorFor(colors, name), fontWeight: FontWeight.w600)),
                ),
                bubble,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Three dots that pulse in turn. Still when the platform asks for less motion.
class TypingDots extends StatefulWidget {
  const TypingDots({super.key, required this.color});
  final Color color;

  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots> with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));
  bool _running = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.disableAnimationsOf(context);
    if (still && _running) {
      _controller.stop();
      _running = false;
    } else if (!still && !_running) {
      _controller.repeat();
      _running = true;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: widget.color.withValues(alpha: _opacityFor(i)),
              ),
            ),
        ],
      ),
    );
  }

  double _opacityFor(int dot) {
    if (!_running) return 0.7;
    final phase = (_controller.value - dot * 0.2) % 1.0;
    return phase < 0.4 ? 1.0 : 0.3;
  }
}
