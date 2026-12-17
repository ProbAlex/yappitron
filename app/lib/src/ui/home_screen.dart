import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../api/realtime.dart';
import '../state/app_state.dart';
import '../state/models.dart';
import 'chat_screen.dart';
import 'devices_screen.dart';
import 'format.dart';
import 'groups/group_tiles.dart';
import 'groups/new_group_screen.dart';
import 'home/chat_row.dart';
import 'link_screen.dart';
import 'settings/settings_screen.dart';
import 'strings/groups.dart';
import 'strings/home.dart';
import 'strings/settings.dart';
import 'theme/theme.dart';
import 'theme/widgets.dart';


class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.app});
  final YapApp app;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String? _selected;
  bool _recoveryDialogOpen = false;

  YapApp get app => widget.app;

  bool _isWide(BuildContext context) => ScreenClass.of(context) == ScreenClass.expanded;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        // The recovery key is shown exactly once, right after it is created.
        final key = app.recoveryKeyToShow;
        if (key != null && !_recoveryDialogOpen) {
          _recoveryDialogOpen = true;
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            if (mounted) await showRecoveryKeyDialog(context, app, key);
            _recoveryDialogOpen = false;
          });
        }
        final wide = _isWide(context);
        final list = _ConversationList(
          app: app,
          selectedId: wide ? _selected : null,
          onOpen: (c) => _open(c, wide),
          onNew: _newChat,
          onNewGroup: _newGroup,
        );
        if (!wide) return list;
        final selected = _selected == null ? null : app.conversation(_selected!);
        return Scaffold(
          body: Row(
            children: [
              SizedBox(width: YapLayout.listPaneWidth, child: list),
              const VerticalDivider(width: 1),
              Expanded(
                child: selected == null
                    ? const YapEmptyState(
                        icon: Icons.forum_outlined,
                        title: HomeStrings.emptyTitle,
                        message: HomeStrings.pickAChat,
                      )
                    : ChatScreen(key: ValueKey(selected.id), app: app, conversationId: selected.id, embedded: true),
              ),
            ],
          ),
        );
      },
    );
  }

  void _open(Conversation c, bool wide) {
    if (wide) {
      setState(() => _selected = c.id);
    } else {
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ChatScreen(app: app, conversationId: c.id),
      ));
    }
  }

  Future<void> _newGroup() async {
    final id = await Navigator.of(context).push<String>(MaterialPageRoute<String>(builder: (_) => NewGroupScreen(app: app)));
    if (id == null || !mounted) return;
    final c = app.conversation(id);
    if (c != null) _open(c, _isWide(context));
  }

  Future<void> _newChat() async {
    final controller = TextEditingController();
    final peer = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text(HomeStrings.newChatTitle),
        content: TextField(
          controller: controller,
          autofocus: true,
          autocorrect: false,
          decoration: const InputDecoration(labelText: HomeStrings.usernameLabel),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text(HomeStrings.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text(HomeStrings.startChat)),
        ],
      ),
    );
    if (peer == null || peer.trim().isEmpty || !mounted) return;
    try {
      final id = await app.startConversation(peer);
      if (!mounted) return;
      _open(app.conversation(id)!, _isWide(context));
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }
}

class _ConversationList extends StatelessWidget {
  const _ConversationList({
    required this.app,
    required this.selectedId,
    required this.onOpen,
    required this.onNew,
    required this.onNewGroup,
  });
  final YapApp app;
  final String? selectedId;
  final ValueChanged<Conversation> onOpen;
  final VoidCallback onNew;
  final VoidCallback onNewGroup;

  @override
  Widget build(BuildContext context) {
    final items = app.conversations;
    final requests = items.where((c) => c.state == ConversationState.invited).toList();
    final chats = items.where((c) => c.state != ConversationState.invited).toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(app.username ?? HomeStrings.appName),
        actions: [
          _LinkDot(status: app.link),
          PopupMenuButton<String>(
            tooltip: HomeStrings.accountTooltip,
            icon: Badge(isLabelVisible: app.pendingLinks.isNotEmpty, child: const Icon(Icons.more_vert)),
            onSelected: (v) {
              if (v == 'logout') app.logout();
              if (v == 'previews') _toggleLinkPreviews(context, app);
              if (v == 'devices') {
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DevicesScreen(app: app)));
              }
              if (v == 'settings') {
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SettingsScreen(app: app)));
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'settings', child: Text(SettingsStrings.menuEntry)),
              PopupMenuItem(
                value: 'devices',
                child: Text(app.pendingLinks.isEmpty ? HomeStrings.menuDevices : HomeStrings.menuDevicesWaiting(app.pendingLinks.length)),
              ),
              PopupMenuItem(value: 'previews', child: Text(app.linkPreviews ? HomeStrings.menuPreviewsOn : HomeStrings.menuPreviewsOff)),
              const PopupMenuItem(value: 'logout', child: Text(HomeStrings.menuLogOut)),
            ],
          ),
        ],
      ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          FloatingActionButton.small(
            heroTag: 'newGroup',
            tooltip: GroupStrings.newGroupTooltip,
            onPressed: onNewGroup,
            child: const Icon(Icons.groups_outlined),
          ),
          const SizedBox(height: YapSpace.md),
          FloatingActionButton.extended(
            heroTag: 'newChat',
            onPressed: onNew,
            icon: const Icon(Icons.add_comment_outlined),
            label: const Text(HomeStrings.newChat),
          ),
        ],
      ),
      body: items.isEmpty
          ? ListView(children: [
              for (final l in app.pendingLinks) _NewDeviceBanner(app: app, link: l),
              const SizedBox(height: YapSpace.xxxl),
              const YapEmptyState(
                icon: Icons.forum_outlined,
                title: HomeStrings.emptyTitle,
                message: HomeStrings.emptyMessage,
              ),
            ])
          : ListView(
              padding: const EdgeInsets.only(bottom: 96),
              children: [
                for (final l in app.pendingLinks) _NewDeviceBanner(app: app, link: l),
                if (requests.isNotEmpty) ...[
                  const YapSectionHeader(title: HomeStrings.messageRequests),
                  for (final c in requests)
                    c.isGroup
                        ? GroupInviteTile(app: app, conversation: c, onOpen: () => onOpen(c))
                        : _RequestTile(app: app, conversation: c, onOpen: () => onOpen(c)),
                  const Divider(),
                ],
                for (final c in chats)
                  c.isGroup
                      ? GroupChatTile(app: app, conversation: c, selected: c.id == selectedId, onTap: () => onOpen(c))
                      : _ChatTile(conversation: c, selected: c.id == selectedId, onTap: () => onOpen(c)),
              ],
            ),
    );
  }
}

/// A new device of this account is waiting to be approved.
class _NewDeviceBanner extends StatelessWidget {
  const _NewDeviceBanner({required this.app, required this.link});
  final YapApp app;
  final PendingLink link;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    return Padding(
      padding: const EdgeInsets.fromLTRB(YapSpace.md, YapSpace.sm, YapSpace.md, 0),
      child: Card(
        color: colors.accentSoft,
        child: ListTile(
          leading: Icon(Icons.devices_other, color: colors.onAccentSoft),
          title: Text(HomeStrings.newDevice(link.name), style: TextStyle(color: colors.onAccentSoft)),
          subtitle: Text(HomeStrings.newDeviceSubtitle, style: TextStyle(color: colors.onAccentSoft)),
          trailing: FilledButton(
            onPressed: () => showApprovalDialog(context, app, link),
            child: const Text(HomeStrings.review),
          ),
        ),
      ),
    );
  }
}

class _ChatTile extends StatelessWidget {
  const _ChatTile({required this.conversation, required this.selected, required this.onTap});
  final Conversation conversation;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final typing = c.liveDraft != null;
    final preview = typing
        ? HomeStrings.typingDraft(c.liveDraft!)
        : c.state == ConversationState.declined
            ? HomeStrings.declined
            : c.stale && c.last == null
                ? HomeStrings.readOnly
                : (c.last == null
                    ? HomeStrings.noMessagesYet
                    : '${c.last!.mine ? HomeStrings.you : ''}${c.last!.summary}');
    return ChatRow(
      selected: selected,
      leading: YapAvatar(name: c.peer),
      title: c.peer,
      preview: preview,
      previewIsTyping: typing,
      time: c.last == null ? null : shortTime(c.last!.time),
      unread: c.unread,
      onTap: onTap,
    );
  }
}

class _RequestTile extends StatelessWidget {
  const _RequestTile({required this.app, required this.conversation, required this.onOpen});
  final YapApp app;
  final Conversation conversation;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    return ChatRow(
      leading: YapAvatar(name: c.peer),
      title: c.peer,
      preview: c.last?.summary ?? HomeStrings.wantsToChat,
      onTap: onOpen,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: HomeStrings.declineTooltip(c.peer),
            icon: const Icon(Icons.close),
            onPressed: () => _run(context, () => app.decline(c)),
          ),
          IconButton(
            tooltip: HomeStrings.acceptTooltip(c.peer),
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

class _LinkDot extends StatelessWidget {
  const _LinkDot({required this.status});
  final RealtimeStatus status;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final (color, label) = switch (status) {
      RealtimeStatus.online => (colors.success, HomeStrings.online),
      RealtimeStatus.connecting => (colors.warning, HomeStrings.connecting),
      RealtimeStatus.offline => (colors.danger, HomeStrings.offline),
    };
    return Semantics(
      label: label,
      child: Tooltip(
        message: label,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm),
          child: Icon(Icons.circle, size: 12, color: color),
        ),
      ),
    );
  }
}

/// Whether this build runs on a touch-first platform (used for composer behaviour).
bool get isTouchPlatform =>
    !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

/// Turning link previews on needs an informed yes: the server fetches the page for the card.
Future<void> _toggleLinkPreviews(BuildContext context, YapApp app) async {
  if (app.linkPreviews) {
    await app.setLinkPreviews(false);
    return;
  }
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text(SettingsStrings.previewsDialogTitle),
      content: const Text(SettingsStrings.previewsDialogBody),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text(SettingsStrings.previewsKeepOff)),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text(SettingsStrings.previewsTurnOn)),
      ],
    ),
  );
  if (ok == true) await app.setLinkPreviews(true);
}
