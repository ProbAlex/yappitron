// The parts of a group chat's screen around the messages: the app bar title, the chat menu
// (typing preview), and the invitation and read-only banners.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../../state/settings.dart';
import '../chat/timer_chip.dart';
import '../chat/chat_controller.dart';
import '../chat/chat_extras.dart';
import '../home/chat_actions_ui.dart';
import '../widgets/action_menu.dart';
import '../settings/chat_settings_sheet.dart';
import '../strings/groups.dart';
import 'group_info_screen.dart';
import '../strings/chat.dart';

/// The title of a group's chat: its name, and how many people are in it. Tapping it opens the
/// group's info.
class GroupAppBarTitle extends StatelessWidget {
  const GroupAppBarTitle({super.key, required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final count = c.members.where((m) => m.active).length;
    return Semantics(
      button: true,
      label: '${c.title}, ${GroupStrings.membersCount(count)}. ${GroupStrings.groupInfo}',
      excludeSemantics: true,
      child: InkWell(
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => GroupInfoScreen(app: app, conversationId: c.id),
        )),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ChatTimerTitle(name: c.title, seconds: app.timerSecondsFor(c)),
            Text(GroupStrings.membersCount(count), style: Theme.of(context).textTheme.labelSmall),
          ],
        ),
      ),
    );
  }
}

/// The same actions that the chat list offers, together with the typing and group controls.
class ChatMenuButton extends StatelessWidget {
  const ChatMenuButton({super.key, required this.app, required this.conversation, this.onDeleted});
  final YapApp app;
  final Conversation conversation;
  final VoidCallback? onDeleted;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final sharing = app.typingModeFor(c) == TypingMode.preview;
    final actions = ChatActionsScope.maybeOf(context);
    final entries = [
      YapMenuAction(label: ChatStrings.searchInChat, icon: Icons.search, onTap: () async {
        final seq = await showChatSearch(context, app, c);
        if (seq != null) actions?.scrollToSeq(seq);
      }),
      YapMenuAction(label: ChatStrings.sharedMedia, icon: Icons.photo_library_outlined, onTap: () async {
        final seq = await showSharedMedia(context, app, c);
        if (seq != null) actions?.scrollToSeq(seq);
      }),
      const YapMenuDivider(),
      YapMenuAction(
        label: GroupStrings.shareTyping,
        icon: sharing ? Icons.check_box_outlined : Icons.check_box_outline_blank,
        onTap: () => app.setTypingMode(c, sharing ? TypingMode.indicator : TypingMode.preview),
      ),
      if (c.isGroup)
        YapMenuAction(
          label: GroupStrings.groupInfo,
          icon: Icons.group_outlined,
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => GroupInfoScreen(
              app: app,
              conversationId: c.id,
              onChatSettings: () => showChatSettingsSheet(context, app, c),
            ),
          )),
        ),
      const YapMenuDivider(),
      ...chatActions(context, app, c, onDeleted: onDeleted).menu,
    ];
    return IconButton(
      tooltip: ChatStrings.chatMenuTooltip,
      icon: const Icon(Icons.more_vert),
      onPressed: () {
        final box = context.findRenderObject() as RenderBox;
        showYapActionMenu(context, entries: entries, anchor: box.localToGlobal(Offset.zero) & box.size);
      },
    );
  }
}

/// An invitation to a group: accept or decline it, like a direct request.
class GroupInviteBanner extends StatelessWidget {
  const GroupInviteBanner({super.key, required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final creator = c.creator ?? c.peer;
    return MaterialBanner(
      content: Text(GroupStrings.inviteBanner(creator, c.title)),
      actions: [
        TextButton(onPressed: () => _run(context, () => app.decline(c)), child: const Text(ChatStrings.decline)),
        FilledButton(onPressed: () => _run(context, () => app.accept(c)), child: const Text(ChatStrings.accept)),
      ],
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

/// This account was removed from the group: the history stays, nothing new comes in.
class GroupRemovedBanner extends StatelessWidget {
  const GroupRemovedBanner({super.key});

  @override
  Widget build(BuildContext context) => const MaterialBanner(
        content: Text(GroupStrings.removedBanner),
        actions: [SizedBox.shrink()],
      );
}
