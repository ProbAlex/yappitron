// A group's info: its name and members, adding and removing people, leaving, and what this
// device shares while typing.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../../state/settings.dart';
import '../chat_screen.dart';
import '../home/chat_actions_ui.dart';
import '../moderation/report_sheet.dart';
import '../strings/chat_actions.dart';
import '../strings/groups.dart';
import '../strings/menu.dart';
import '../strings/moderation.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import '../widgets/action_menu.dart';
import 'group_avatar.dart';

class GroupInfoScreen extends StatefulWidget {
  const GroupInfoScreen({
    super.key,
    required this.app,
    required this.conversationId,
    this.onChatSettings,
    this.onOpenChatSettings,
  });
  final YapApp app;
  final String conversationId;

  /// Opens the chat settings (owned by another part of the app). Shown when given.
  final VoidCallback? onChatSettings;

  /// Opens the chat settings using this screen's own live [BuildContext]. Preferred over
  /// [onChatSettings] so sheets never anchor to a deactivated parent route.
  final void Function(BuildContext context)? onOpenChatSettings;

  @override
  State<GroupInfoScreen> createState() => _GroupInfoScreenState();
}

class _GroupInfoScreenState extends State<GroupInfoScreen> {
  late Listenable _listenable;

  Listenable _createListenable() => Listenable.merge([
        widget.app.messagesChanges(widget.conversationId),
        widget.app.chatListChanges,
        widget.app.rootChanges,
      ]);

  @override
  void initState() {
    super.initState();
    _listenable = _createListenable();
  }

  @override
  void didUpdateWidget(GroupInfoScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app ||
        oldWidget.conversationId != widget.conversationId) {
      _listenable = _createListenable();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final c = widget.app.conversation(widget.conversationId);
        if (c == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text(GroupStrings.groupGone)),
          );
        }
        return _GroupInfoBody(
          app: widget.app,
          conversation: c,
          onChatSettings: widget.onChatSettings,
          onOpenChatSettings: widget.onOpenChatSettings,
        );
      },
    );
  }
}

class _GroupInfoBody extends StatelessWidget {
  const _GroupInfoBody({
    required this.app,
    required this.conversation,
    this.onChatSettings,
    this.onOpenChatSettings,
  });
  final YapApp app;
  final Conversation conversation;
  final VoidCallback? onChatSettings;
  final void Function(BuildContext context)? onOpenChatSettings;

  bool get _isCreator => conversation.creator != null && conversation.creator == app.username;
  bool get _canChange => conversation.state == ConversationState.joined && !conversation.stale;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final me = app.username;
    final shown = [for (final m in c.members) if (m.username != me && m.active) m];
    final active = c.members.where((m) => m.active).length;
    final sharing = app.typingModeFor(c) == TypingMode.preview;
    return Scaffold(
      appBar: AppBar(title: const Text(GroupStrings.groupInfo)),
      body: ListView(
        padding: const EdgeInsets.only(bottom: YapSpace.xxl),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: YapLayout.maxContentWidth),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: YapSpace.lg,
                      vertical: YapSpace.xl,
                    ),
                    child: Column(
                      children: [
                        GroupAvatar(
                          names: [for (final m in shown) m.username],
                          size: YapAvatar.large,
                        ),
                        const SizedBox(height: YapSpace.sm),
                        Semantics(
                          header: true,
                          child: Text(
                            c.title,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                        const SizedBox(height: YapSpace.xxs),
                        Text(
                          GroupStrings.membersCount(active),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  YapSettingsTile(
                    title: GroupStrings.name,
                    subtitle: c.name ?? c.title,
                    icon: Icons.edit_outlined,
                    onTap: _canChange ? () => _rename(context) : null,
                  ),
                  const YapSectionHeader(title: GroupStrings.members),
                  for (final m in c.members.where((m) => m.state != 'removed' || m.username == me))
                    _memberRow(context, m, me),
                  if (_canChange)
                    ListTile(
                      leading: const Icon(Icons.person_add_alt_outlined),
                      title: const Text(GroupStrings.addMember),
                      onTap: () => _add(context),
                    ),
                  const YapSectionHeader(title: 'Chat'),
                  YapSwitchTile(
                    title: GroupStrings.shareTyping,
                    subtitle: GroupStrings.shareTypingHelp,
                    icon: Icons.keyboard_alt_outlined,
                    value: sharing,
                    onChanged: (on) => app.setTypingMode(c, on ? TypingMode.preview : TypingMode.indicator),
                  ),
                  if (onOpenChatSettings != null || onChatSettings != null)
                    YapSettingsTile(
                      title: GroupStrings.chatSettings,
                      icon: Icons.tune,
                      onTap: () {
                        if (onOpenChatSettings != null) {
                          onOpenChatSettings!(context);
                        } else {
                          onChatSettings?.call();
                        }
                      },
                    ),
                  if (c.state == ConversationState.joined)
                    ListTile(
                      leading: Icon(Icons.logout, color: context.yap.danger),
                      title: Text(GroupStrings.leaveGroup, style: TextStyle(color: context.yap.danger)),
                      onTap: () => _leave(context),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// A member's row. Long-press (or right-click, or the keyboard) opens: Message, Block or Unblock,
  /// and Remove from group for the creator.
  Widget _memberRow(BuildContext context, GroupMember m, String? me) {
    final isMe = m.username == me;
    final canRemove = _isCreator && _canChange && !isMe && m.state != 'removed';
    final blocked = app.isBlocked(m.username);
    final entries = <YapMenuEntry>[
      if (!isMe)
        YapMenuAction(
          label: MenuStrings.message,
          icon: Icons.chat_bubble_outline,
          onTap: () => _message(context, m.username),
        ),
      if (!isMe)
        YapMenuAction(
          label: ModerationStrings.reportAction,
          icon: Icons.flag_outlined,
          onTap: () {
            if (!context.mounted) return;
            showReportSheet(
              context,
              app,
              targetUsername: m.username,
              conversationId: conversation.id,
            );
          },
        ),
      if (!isMe)
        blocked
            ? YapMenuAction(
                label: ChatActionStrings.unblock,
                icon: Icons.lock_open_outlined,
                onTap: () => unblockPerson(context, app, m.username),
              )
            : YapMenuAction(
                label: ChatActionStrings.blockAction,
                icon: Icons.block,
                destructive: true,
                onTap: () => confirmAndBlockPerson(context, app, m.username),
              ),
      if (canRemove) ...[
        const YapMenuDivider(),
        YapMenuAction(
          label: MenuStrings.removeFromGroup,
          icon: Icons.person_remove_outlined,
          destructive: true,
          onTap: () => _remove(context, m.username),
        ),
      ],
    ];
    return YapMenuTarget(
      entries: entries,
      child: ListTile(
        leading: YapAvatar(name: m.username, size: YapAvatar.small),
        title: Text(
          isMe ? '$me ${GroupStrings.youSuffix}' : m.username,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Wrap(
          spacing: YapSpace.xs,
          runSpacing: YapSpace.xs,
          children: [
            PillBadge(label: _stateLabel(m.state), background: _stateColor(context, m.state), foreground: _stateText(context, m.state)),
            if (m.username == conversation.creator) PillBadge(label: GroupStrings.creator),
          ],
        ),
        trailing: canRemove
            ? IconButton(
                tooltip: GroupStrings.removeMemberTooltip(m.username),
                icon: const Icon(Icons.person_remove_outlined),
                onPressed: () => _remove(context, m.username),
              )
            : null,
      ),
    );
  }

  /// Opens the direct chat with [who] (starting one if there is none), on top of this screen.
  Future<void> _message(BuildContext context, String who) async {
    try {
      String? id;
      for (final x in app.conversations) {
        if (!x.isGroup && x.peer == who && x.state != ConversationState.declined && !x.stale) {
          id = x.id;
          break;
        }
      }
      id ??= await app.startConversation(who);
      if (!context.mounted) return;
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ChatScreen(app: app, conversationId: id!)));
    } catch (e) {
      if (context.mounted) _report(context, e);
    }
  }

  String _stateLabel(String state) => switch (state) {
        'joined' => GroupStrings.stateJoined,
        'invited' => GroupStrings.stateInvited,
        'left' => GroupStrings.stateLeft,
        'declined' => GroupStrings.stateDeclined,
        _ => GroupStrings.stateRemoved,
      };

  Color _stateColor(BuildContext context, String state) =>
      state == 'joined' ? context.yap.accentSoft : context.yap.surfaceRaised;

  Color _stateText(BuildContext context, String state) =>
      state == 'joined' ? context.yap.onAccentSoft : context.yap.textMuted;

  void _report(BuildContext context, Object e) {
    final text = e is ApiException ? e.message : 'Something went wrong. Try again.';
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _rename(BuildContext context) async {
    var value = conversation.name ?? '';
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text(GroupStrings.renameGroup),
        content: TextFormField(
          initialValue: value,
          autofocus: true,
          maxLength: 64,
          decoration: const InputDecoration(labelText: GroupStrings.groupNameField),
          onChanged: (v) => value = v,
          onFieldSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text(GroupStrings.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, value), child: const Text(GroupStrings.save)),
        ],
      ),
    );
    if (name == null || !context.mounted) return;
    try {
      await app.renameGroup(conversation, name);
    } catch (e) {
      if (context.mounted) _report(context, e);
    }
  }

  Future<void> _add(BuildContext context) async {
    var value = '';
    final who = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text(GroupStrings.addMemberTitle),
        content: TextFormField(
          autofocus: true,
          autocorrect: false,
          decoration: const InputDecoration(labelText: GroupStrings.addMemberField),
          onChanged: (v) => value = v,
          onFieldSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text(GroupStrings.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, value), child: const Text(GroupStrings.add)),
        ],
      ),
    );
    if (who == null || who.trim().isEmpty || !context.mounted) return;
    try {
      await app.addMember(conversation, who);
    } catch (e) {
      if (context.mounted) _report(context, e);
    }
  }

  Future<void> _remove(BuildContext context, String who) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(GroupStrings.removeMemberTitle(who)),
        content: const Text(GroupStrings.removeMemberBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text(GroupStrings.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text(GroupStrings.remove)),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      await app.removeMember(conversation, who);
    } catch (e) {
      if (context.mounted) _report(context, e);
    }
  }

  Future<void> _leave(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text(GroupStrings.leaveGroupTitle),
        content: const Text(GroupStrings.leaveGroupBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text(GroupStrings.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text(GroupStrings.leave)),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      await app.leaveGroup(conversation);
      if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    } catch (e) {
      if (context.mounted) _report(context, e);
    }
  }
}
