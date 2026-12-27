// One row of the chat list, for people and groups alike: avatar, name, a line of preview, the time,
// unread state and the row's actions. A long-press (phones) or a right-click (desktop) opens the
// row's menu (see action_menu.dart), and desktop also shows a "..." button on hover or focus. On
// phones a swipe reveals the two start and end actions (see swipe_row.dart). Every action is in the
// menu, so the keyboard and screen readers reach them without a swipe.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:material_ui/material_ui.dart';

import '../../state/receipt_policy.dart';
import '../strings/home.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import '../theme/ghost_bubble.dart';
import '../widgets/action_menu.dart';
import 'swipe_row.dart';

/// Row height: a fixed 72 dp so the list scrolls evenly and the touch targets stay generous.
const double chatRowHeight = 72;

/// Whether this platform is touch-first for the swipe panels. On the web this follows the
/// browser's user agent through `defaultTargetPlatform`, so a phone gets swipes and a desktop
/// browser (even a narrow one) gets the row menu only.
bool get isTouchSwipePlatform =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

class ChatRow extends StatefulWidget {
  const ChatRow({
    super.key,
    required this.leading,
    required this.title,
    required this.preview,
    this.previewIsTyping = false,
    this.time,
    this.unread = 0,
    this.markedUnread = false,
    this.pinned = false,
    this.muted = false,
    this.delivery,
    this.selected = false,
    this.onTap,
    this.trailing,
    this.swipeStart = const [],
    this.swipeEnd = const [],
    this.menu = const [],
    this.menuBuilder,
    this.menuLabel,
    this.showDivider = true,
    this.avatarSize = 46,
  });

  final Widget leading;
  final String title;
  final String preview;

  /// Someone is typing: the preview takes the accent colour and the dots show.
  final bool previewIsTyping;
  final String? time;
  final int unread;

  /// "Mark as unread" is on: a glowing dot instead of a count.
  final bool markedUnread;
  final bool pinned;
  final bool muted;

  /// Delivery state of my last message in a direct chat. Null when the tick does not apply.
  final MessageReceipt? delivery;
  final bool selected;
  final VoidCallback? onTap;

  /// Replaces the time and count (invitations show accept and decline here).
  final Widget? trailing;

  /// Revealed by a swipe to the right (phones).
  final List<YapMenuAction> swipeStart;

  /// Revealed by a swipe to the left (phones).
  final List<YapMenuAction> swipeEnd;

  /// The row's menu: long-press, right-click, the "..." button and the keyboard open it.
  final List<YapMenuEntry> menu;

  /// Optional lazy builder for the row's menu, preferred over [menu] to avoid building action
  /// lists on every row rebuild.
  final List<YapMenuEntry> Function()? menuBuilder;

  /// Tooltip and name of the "..." button (desktop).
  final String? menuLabel;

  /// Whether to draw the indented bottom hairline divider.
  final bool showDivider;

  /// Width reserved for the leading avatar, used to align the row divider.
  final double avatarSize;

  @override
  State<ChatRow> createState() => _ChatRowState();
}

class _ChatRowState extends State<ChatRow> {
  bool _focused = false;
  final ValueNotifier<bool> _pressed = ValueNotifier<bool>(false);
  Offset? _downPos;

  void _setPressed(bool v) {
    if (_pressed.value != v) _pressed.value = v;
  }

  @override
  void dispose() {
    _pressed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final text = Theme.of(context).textTheme;
    final unreadRow = widget.unread > 0;
    final wide = ScreenClass.of(context) == ScreenClass.expanded;
    final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.6;
    final showTime = widget.time != null && !(largeText && (unreadRow || widget.markedUnread));
    final reduced = YapMotion.reduced(context);

    final borderRadius = BorderRadius.circular(YapRadius.md);
    final Widget? defaultTrailing = widget.trailing == null &&
            (widget.time != null || unreadRow || widget.markedUnread)
        ? Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showTime)
                Text(
                  widget.time!,
                  style: text.labelSmall?.copyWith(
                    fontFeatures: const [
                      FontFeature.tabularFigures(),
                    ],
                    color: unreadRow ? c.accent : c.textMuted,
                    fontWeight: unreadRow
                        ? FontWeight.w600
                        : FontWeight.w500,
                  ),
                ),
              if (unreadRow) ...[
                if (showTime) const SizedBox(height: YapSpace.xs),
                PillBadge(
                  label: widget.unread > 99 ? '99+' : '${widget.unread}',
                ),
              ] else if (widget.markedUnread) ...[
                if (showTime) const SizedBox(height: YapSpace.xs + 2),
                _UnreadDot(
                  color: c.accent,
                  label: HomeStrings.markedUnreadLabel,
                ),
              ],
            ],
          )
        : null;

    final titleRow = Row(
      children: [
        Flexible(
          child: Text(
            widget.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.titleMedium?.copyWith(
              color: widget.selected ? c.onAccentSoft : c.text,
              fontWeight: unreadRow ? FontWeight.w700 : FontWeight.w600,
            ),
          ),
        ),
        if (widget.pinned) ...[
          const SizedBox(width: YapSpace.xs),
          Icon(
            Icons.push_pin_outlined,
            size: 14,
            color: c.textMuted,
            semanticLabel: HomeStrings.pinnedLabel,
          ),
        ],
        if (widget.muted) ...[
          const SizedBox(width: YapSpace.xs),
          Icon(
            Icons.notifications_off_outlined,
            size: 14,
            color: c.textMuted,
            semanticLabel: HomeStrings.mutedLabel,
          ),
        ],
      ],
    );

    final previewLine = _PreviewLine(
      text: widget.preview,
      typing: widget.previewIsTyping,
      delivery: widget.delivery,
    );

    final mainButton = Expanded(
      child: MergeSemantics(
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: borderRadius,
          hoverColor: c.surfaceRaised.withValues(alpha: 0.6),
          focusColor: c.surfaceRaised.withValues(alpha: 0.6),
          onFocusChange: (f) {
            if (_focused != f && mounted) setState(() => _focused = f);
          },
          child: Semantics(
            button: widget.onTap != null,
            selected: widget.selected,
            enabled: widget.onTap != null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: chatRowHeight),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  YapSpace.sm,
                  YapSpace.sm + 2,
                  widget.trailing != null ? YapSpace.xs : YapSpace.sm,
                  YapSpace.sm + 2,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    ExcludeSemantics(child: widget.leading),
                    const SizedBox(width: YapSpace.md),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          titleRow,
                          const SizedBox(height: 2),
                          previewLine,
                        ],
                      ),
                    ),
                    if (defaultTrailing != null) ...[
                      const SizedBox(width: YapSpace.sm),
                      defaultTrailing,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm),
      child: Material(
        type: MaterialType.transparency,
        child: Ink(
          decoration: BoxDecoration(
            color: widget.selected ? c.accentSoft : null,
            borderRadius: borderRadius,
            border: _focused ? Border.all(color: c.accent, width: 2) : null,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              mainButton,
              if (widget.trailing != null)
                Padding(
                  padding: const EdgeInsets.only(right: YapSpace.sm),
                  child: widget.trailing!,
                ),
            ],
          ),
        ),
      ),
    );

    final hasMenu = widget.menuBuilder != null || widget.menu.isNotEmpty;
    final target = YapMenuTarget(
      entries: widget.menuBuilder == null ? widget.menu : null,
      entriesBuilder: widget.menuBuilder,
      showMoreButton: wide && hasMenu,
      moreLabel: widget.menuLabel ?? HomeStrings.moreActions(widget.title),
      child: row,
    );

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        target,
        if (widget.showDivider)
          Padding(
            padding: EdgeInsets.only(
              left: YapSpace.sm + YapSpace.sm + widget.avatarSize + YapSpace.md,
              right: YapSpace.lg,
            ),
            child: Divider(height: 1, thickness: 0.5, color: c.divider),
          ),
      ],
    );

    final rowContent = SwipeRow(
      enabled: !wide && isTouchSwipePlatform,
      startActions: widget.swipeStart,
      endActions: widget.swipeEnd,
      onDragStart: () => _setPressed(false),
      child: body,
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        _downPos = e.position;
        _setPressed(true);
      },
      onPointerMove: (e) {
        final origin = _downPos;
        if (origin != null && (e.position - origin).distance > kTouchSlop) {
          _downPos = null;
          _setPressed(false);
        }
      },
      onPointerUp: (_) {
        _downPos = null;
        _setPressed(false);
      },
      onPointerCancel: (_) {
        _downPos = null;
        _setPressed(false);
      },
      child: ValueListenableBuilder<bool>(
        valueListenable: _pressed,
        child: rowContent,
        builder: (context, pressed, child) => AnimatedScale(
          scale: pressed && !reduced ? 0.985 : 1,
          duration: YapMotion.duration(context, YapMotion.fast),
          curve: YapMotion.enter,
          child: child,
        ),
      ),
    );
  }
}

/// The preview line: the delivery tick for my last message, or the live typing dots and text.
class _PreviewLine extends StatelessWidget {
  const _PreviewLine({required this.text, required this.typing, this.delivery});
  final String text;
  final bool typing;
  final MessageReceipt? delivery;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final style = Theme.of(context).textTheme.bodySmall;
    if (typing) {
      return Row(
        children: [
          SizedBox(
            width: 34,
            height: 20,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: const GhostDots(
                glow: false,
                semanticsLabel: HomeStrings.typingIndicator,
              ),
            ),
          ),
          const SizedBox(width: YapSpace.xs),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style?.copyWith(
                color: c.accent,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      );
    }
    final tick = switch (delivery) {
      null => null,
      MessageReceipt.read => (Icons.done_all, c.accent),
      MessageReceipt.delivered => (Icons.done_all, c.textMuted),
      MessageReceipt.sent => (Icons.done, c.textMuted),
    };
    return Row(
      children: [
        if (tick != null) ...[
          Icon(tick.$1, size: 14, color: tick.$2),
          const SizedBox(width: YapSpace.xxs),
        ],
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style?.copyWith(
              color: c.textMuted,
              fontWeight: FontWeight.w400,
            ),
          ),
        ),
      ],
    );
  }
}

/// A crisp solid dot: a chat marked unread with no count.
class _UnreadDot extends StatelessWidget {
  const _UnreadDot({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      child: ExcludeSemantics(
        child: Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color),
        ),
      ),
    );
  }
}
