// Chat list rows for groups: the open chat's row, and an invitation waiting for an answer.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../format.dart';
import '../strings/groups.dart';
import 'group_avatar.dart';
import 'group_text.dart';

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
    final scheme = Theme.of(context).colorScheme;
    final last = c.last;
    final line = lastLine(last: last, senderName: last?.sender);
    return ListTile(
      selected: selected,
      leading: GroupAvatar(names: _others(c, app.username)),
      title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        typing ?? (c.stale ? GroupStrings.removedBanner.split('.').first : line),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: typing == null ? null : TextStyle(color: scheme.primary, fontStyle: FontStyle.italic),
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (last != null) Text(shortTime(last.time), style: Theme.of(context).textTheme.labelSmall),
          if (c.unread > 0) Badge(label: Text('${c.unread}'), backgroundColor: scheme.primary),
        ],
      ),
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
    return ListTile(
      leading: GroupAvatar(names: who),
      title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${GroupStrings.invitedYou(creator, c.title)}\n${GroupStrings.withPeople(who.join(', '))}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      isThreeLine: false,
      onTap: onOpen,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Decline ${c.title}',
            icon: const Icon(Icons.close),
            onPressed: () => _run(context, () => app.decline(c)),
          ),
          IconButton(
            tooltip: 'Accept ${c.title}',
            icon: Icon(Icons.check, color: Theme.of(context).colorScheme.primary),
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
