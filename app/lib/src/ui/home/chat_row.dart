// One row of the chat list, for people and groups alike: avatar, name, a line of preview, the time,
// unread state and the row's actions. On phones a swipe reveals actions (see swipe_row.dart); on
// desktop a "..." button appears on hover or focus. Every action is also in that menu, so the keyboard
// and screen readers reach them without a swipe.

import 'package:material_ui/material_ui.dart';

import '../../state/receipt_policy.dart';
import '../strings/home.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import '../theme/ghost_bubble.dart';
import 'swipe_row.dart';

export 'swipe_row.dart' show ChatRowAction;

/// Row height: a fixed 72 dp so the list scrolls evenly and the touch targets stay generous.
const double chatRowHeight = 72;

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
    this.onLongPress,
    this.trailing,
    this.swipeStart = const [],
    this.swipeEnd = const [],
    this.menu,
    this.menuLabel,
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

  // TODO(menu): the long-press menu component replaces this callback's use here.
  final VoidCallback? onLongPress;

  /// Replaces the time and count (invitations show accept and decline here).
  final Widget? trailing;

  /// Revealed by a swipe to the right (phones).
  final List<ChatRowAction> swipeStart;

  /// Revealed by a swipe to the left (phones).
  final List<ChatRowAction> swipeEnd;

  /// The actions in the "..." menu. Defaults to the swipe actions, start then end.
  final List<ChatRowAction>? menu;

  /// Tooltip and name of the "..." button.
  final String? menuLabel;

  @override
  State<ChatRow> createState() => _ChatRowState();
}

class _ChatRowState extends State<ChatRow> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  List<ChatRowAction> get _menu =>
      widget.menu ?? [...widget.swipeStart, ...widget.swipeEnd];

  void _setPressed(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final text = Theme.of(context).textTheme;
    final unreadRow = widget.unread > 0;
    final wide = ScreenClass.of(context) == ScreenClass.expanded;
    final menu = _menu;
    final reduced = YapMotion.reduced(context);

    final row = SizedBox(
      height: chatRowHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm),
        child: ListTile(
          selected: widget.selected,
          selectedTileColor: c.accentSoft,
          selectedColor: c.onAccentSoft,
          tileColor: _hovered && !widget.selected
              ? c.surfaceRaised.withValues(alpha: 0.6)
              : null,
          hoverColor: c.surfaceRaised.withValues(alpha: 0.6),
          focusColor: c.surfaceRaised.withValues(alpha: 0.6),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(YapRadius.md),
            side: _focused
                ? BorderSide(color: c.accent, width: 2)
                : BorderSide.none,
          ),
          contentPadding: const EdgeInsets.symmetric(horizontal: YapSpace.md),
          horizontalTitleGap: YapSpace.md,
          minLeadingWidth: YapAvatar.medium,
          minVerticalPadding: 0,
          leading: widget.leading,
          title: Row(
            children: [
              Flexible(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleSmall?.copyWith(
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
          ),
          subtitle: _PreviewLine(
            text: widget.preview,
            typing: widget.previewIsTyping,
            delivery: widget.delivery,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.trailing != null)
                widget.trailing!
              else if (widget.time != null || unreadRow || widget.markedUnread)
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.time != null)
                      Text(
                        widget.time!,
                        style: text.labelSmall?.copyWith(
                          color: unreadRow ? c.accent : c.textMuted,
                          fontWeight: unreadRow
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    if (unreadRow) ...[
                      const SizedBox(height: YapSpace.xs),
                      PillBadge(
                        label: widget.unread > 99 ? '99+' : '${widget.unread}',
                      ),
                    ] else if (widget.markedUnread) ...[
                      const SizedBox(height: YapSpace.xs + 2),
                      _GlowDot(
                        color: c.accent,
                        label: HomeStrings.markedUnreadLabel,
                      ),
                    ],
                  ],
                ),
              if (menu.isNotEmpty)
                _RowMenu(
                  actions: menu,
                  label:
                      widget.menuLabel ?? HomeStrings.moreActions(widget.title),
                  visible: _hovered || _focused,
                ),
            ],
          ),
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
        ),
      ),
    );

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row,
        Padding(
          padding: const EdgeInsets.only(left: 8 + 12 + YapAvatar.medium + 12),
          child: Divider(height: 1, thickness: 1, color: c.divider),
        ),
      ],
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed && !reduced ? 0.98 : 1,
        duration: YapMotion.duration(
          context,
          const Duration(milliseconds: 140),
        ),
        curve: Curves.easeOutBack,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: (f) => setState(() => _focused = f),
            child: SwipeRow(
              enabled: !wide,
              startActions: widget.swipeStart,
              endActions: widget.swipeEnd,
              child: body,
            ),
          ),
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
    final style = Theme.of(context).textTheme.bodyMedium;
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
                fontStyle: FontStyle.italic,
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
            style: style?.copyWith(color: c.textMuted),
          ),
        ),
      ],
    );
  }
}

/// A small glowing dot: a chat marked unread with no count.
class _GlowDot extends StatelessWidget {
  const _GlowDot({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      child: ExcludeSemantics(
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: 0.5),
                blurRadius: 6,
                spreadRadius: 1,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The "..." button with the row's actions. Kept in the tree at all times so keyboard focus reaches
/// it; only its opacity follows hover and focus.
class _RowMenu extends StatelessWidget {
  const _RowMenu({
    required this.actions,
    required this.label,
    required this.visible,
  });
  final List<ChatRowAction> actions;
  final String label;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return AnimatedOpacity(
      opacity: visible ? 1 : 0,
      duration: YapMotion.duration(context, YapMotion.fast),
      child: PopupMenuButton<int>(
        tooltip: label,
        icon: Icon(Icons.more_horiz, color: c.textMuted),
        onSelected: (i) => actions[i].onPressed(),
        itemBuilder: (_) => [
          for (var i = 0; i < actions.length; i++)
            PopupMenuItem<int>(
              value: i,
              child: Row(
                children: [
                  Icon(
                    actions[i].icon,
                    size: 20,
                    color: actions[i].destructive ? c.danger : c.text,
                  ),
                  const SizedBox(width: YapSpace.md),
                  Flexible(
                    child: Text(
                      actions[i].label,
                      style: TextStyle(
                        color: actions[i].destructive ? c.danger : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
