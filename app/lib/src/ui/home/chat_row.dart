// One row of the chat list, for people and groups alike: avatar, title, one line of preview,
// the time and an unread count. Colours and sizes come from the design tokens.

import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/widgets.dart';

class ChatRow extends StatelessWidget {
  const ChatRow({
    super.key,
    required this.leading,
    required this.title,
    required this.preview,
    this.previewIsTyping = false,
    this.time,
    this.unread = 0,
    this.selected = false,
    this.onTap,
    this.trailing,
  });

  final Widget leading;
  final String title;
  final String preview;

  /// Someone is typing: the preview takes the accent colour and an italic.
  final bool previewIsTyping;
  final String? time;
  final int unread;
  final bool selected;
  final VoidCallback? onTap;

  /// Replaces the time and count (invitations show accept and decline here).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final text = Theme.of(context).textTheme;
    final unreadRow = unread > 0;
    // A ListTile on purpose: it carries the button, selected and merged-name semantics the tests
    // and screen readers already rely on.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm, vertical: YapSpace.xxs),
      child: ListTile(
        selected: selected,
        selectedTileColor: colors.accentSoft,
        selectedColor: colors.onAccentSoft,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(YapRadius.md)),
        contentPadding: const EdgeInsets.symmetric(horizontal: YapSpace.md, vertical: YapSpace.xxs),
        minVerticalPadding: YapSpace.sm,
        leading: leading,
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: text.titleSmall?.copyWith(fontWeight: unreadRow ? FontWeight.w700 : FontWeight.w600),
        ),
        subtitle: Text(
          preview,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: previewIsTyping
              ? TextStyle(color: colors.accent, fontStyle: FontStyle.italic)
              : null,
        ),
        trailing: trailing ??
            (time == null && !unreadRow
                ? null
                : Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (time != null)
                        Text(time!, style: text.labelSmall?.copyWith(color: unreadRow ? colors.accent : colors.textMuted)),
                      if (unreadRow) ...[
                        const SizedBox(height: YapSpace.xs),
                        PillBadge(label: unread > 99 ? '99+' : '$unread'),
                      ],
                    ],
                  )),
        onTap: onTap,
      ),
    );
  }
}
