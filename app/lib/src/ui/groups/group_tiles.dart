// Chat list rows for groups: the open chat's row, and an invitation waiting for an answer.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../format.dart';
import '../home/chat_row.dart';
import '../strings/groups.dart';
import '../theme/theme.dart';
import 'group_avatar.dart';
import 'group_text.dart';
import '../strings/home.dart';

/// Everyone in the group except me, in the order the server lists them.
List<String> _others(Conversation c, String? me) =>
    [for (final m in c.members) if (m.username != me && m.active) m.username];

class GroupChatTile extends StatelessWidget {
  const GroupChatTile({super.key, required this.app, required this.conversation, required this.selected, required this.onTap});
  final YapApp app;
  final Conversation conversation;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final typing = typingSummary(c.typingNames);
    final last = c.last;
    final line = lastLine(last: last, senderName: last?.sender);
    return ChatRow(
      selected: selected,
      leading: GroupAvatar(names: _others(c, app.username)),
      title: c.title,
      preview: typing ?? (c.stale ? GroupStrings.removedLine : line),
      previewIsTyping: typing != null,
      time: last == null ? null : shortTime(last.time),
      unread: c.unread,
      onTap: onTap,
    );
  }
}

/// A group invitation, in the message requests section.
class GroupInviteTile extends StatelessWidget {
  const GroupInviteTile({super.key, required this.app, required this.conversation, required this.onOpen});
  final YapApp app;
  final Conversation conversation;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final who = _others(c, app.username);
    final creator = c.creator ?? (who.isEmpty ? GroupStrings.groupFallback : who.first);
    return ChatRow(
      leading: GroupAvatar(names: who),
      title: c.title,
      preview: '${GroupStrings.invitedYou(creator, c.title)}\n${GroupStrings.withPeople(who.join(', '))}',
      onTap: onOpen,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: HomeStrings.declineTooltip(c.title),
            icon: const Icon(Icons.close),
            onPressed: () => _run(context, () => app.decline(c)),
          ),
          IconButton(
            tooltip: HomeStrings.acceptTooltip(c.title),
            icon: Icon(Icons.check, color: context.yap.accent),
            onPressed: () => _run(context, () => app.accept(c)),
          ),
        ],
      ),
    );
  }

  Future<void> _run(BuildContext context, Future<void> Function() action) async {
    try {
      await action();
    } on ApiException catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }
}
