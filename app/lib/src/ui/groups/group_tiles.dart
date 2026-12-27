// Chat list rows for groups: the open chat's row, and an invitation waiting for an answer.

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../home/chat_preview.dart';
import '../home/chat_row.dart';
import '../home/chat_actions_ui.dart';
import '../strings/groups.dart';
import '../strings/home.dart';
import '../theme/theme.dart';
import 'group_avatar.dart';

/// Everyone in the group except me, in the order the server lists them.
List<String> _others(Conversation c, String? me) => [
  for (final m in c.members)
    if (m.username != me && m.active) m.username,
];

class GroupChatTile extends StatelessWidget {
  const GroupChatTile({
    super.key,
    required this.app,
    required this.conversation,
    required this.selected,
    required this.onTap,
    this.onDeleted,
    this.wide,
    this.showDivider = true,
    this.ringColor,
  });
  final YapApp app;
  final Conversation conversation;
  final bool selected;
  final VoidCallback onTap;

  /// Called after deleting or leaving this chat, so a wide layout can clear the open pane.
  final VoidCallback? onDeleted;

  /// Whether the enclosing list is in the wide two-pane layout. Defaults to [ScreenClass.expanded].
  final bool? wide;

  /// Whether to draw the indented bottom divider.
  final bool showDivider;

  /// Background colour used for the overlapping avatar cutout rings.
  final Color? ringColor;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final last = lastVisibleMessage(c, blocked: app.blockedUsernames);
    final pref = app.settings.prefOf(c.id);
    final isWide = wide ?? ScreenClass.of(context) == ScreenClass.expanded;
    final swipeActions = !isWide && isTouchSwipePlatform
        ? chatActions(context, app, c, onDeleted: onDeleted)
        : null;
    final who = _others(c, app.username);
    final avatarDiameter = who.length <= 1 ? 46.0 : 32.0;
    final avatarWidth = who.length <= 1
        ? 46.0
        : GroupAvatar.widthFor(who.length, avatarDiameter);
    final ring = selected ? context.yap.accentSoft : ringColor;
    final now = DateTime.now();
    return ListenableBuilder(
      listenable: app.typingChanges(c.id),
      builder: (context, _) {
        final preview = chatPreview(c, blocked: app.blockedUsernames);
        return ChatRow(
          selected: selected,
          leading: GroupAvatar(
            names: who,
            size: avatarDiameter,
            ringColor: ring,
          ),
          avatarSize: avatarWidth,
          showDivider: showDivider,
          title: c.title,
          preview: c.stale && !preview.typing
              ? GroupStrings.removedLine
              : preview.text,
          previewIsTyping: preview.typing,
          time: last == null ? null : listTime(last.time, now),
          unread: c.unread,
          markedUnread: pref.markedUnread && c.unread == 0,
          pinned: pref.isPinned,
          muted: app.isMuted(c.id),
          onTap: onTap,
          swipeStart: swipeActions?.swipeStart ?? const [],
          swipeEnd: swipeActions?.swipeEnd ?? const [],
          menuBuilder: () =>
              chatActions(context, app, c, onDeleted: onDeleted).menu,
          menuLabel: HomeStrings.moreActions(c.title),
        );
      },
    );
  }
}

/// A group invitation, in the message requests section.
class GroupInviteTile extends StatelessWidget {
  const GroupInviteTile({
    super.key,
    required this.app,
    required this.conversation,
    required this.onOpen,
    this.showDivider = true,
    this.ringColor,
  });
  final YapApp app;
  final Conversation conversation;
  final VoidCallback onOpen;
  final bool showDivider;
  final Color? ringColor;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final who = _others(c, app.username);
    final avatarDiameter = who.length <= 1 ? 46.0 : 32.0;
    final avatarWidth = who.length <= 1
        ? 46.0
        : GroupAvatar.widthFor(who.length, avatarDiameter);
    final creator =
        c.creator ?? (who.isEmpty ? GroupStrings.groupFallback : who.first);
    return ChatRow(
      leading: GroupAvatar(
        names: who,
        size: avatarDiameter,
        ringColor: ringColor,
      ),
      avatarSize: avatarWidth,
      showDivider: showDivider,
      title: c.title,
      preview: who.isEmpty
          ? GroupStrings.invitedYou(creator, c.title)
          : '${GroupStrings.invitedYou(creator, c.title)} · ${GroupStrings.withPeople(who.join(', '))}',
      onTap: onOpen,
      trailing: requestButtons(context, app, c),
      menuBuilder: () => requestMenu(context, app, c),
      menuLabel: HomeStrings.moreActions(c.title),
    );
  }
}
