// The chat list: the Chats header (large title that collapses, compose button, account menu), the
// connection pill (only when not connected), search, filter chips, the rows and the empty, loading
// and no-match states. Rows come from chat_row.dart; their actions from chat_actions_ui.dart.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../api/realtime.dart';
import '../../push/push_base.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../../state/receipt_policy.dart';
import '../devices_screen.dart';
import '../groups/group_tiles.dart';
import '../settings/settings_screen.dart';
import '../strings/chat_actions.dart';
import '../strings/home.dart';
import '../strings/notifications.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/skeleton.dart';
import '../theme/widgets.dart';
import 'chat_preview.dart';
import 'chat_row.dart';
import 'compose.dart';
import 'device_banner.dart';
import 'chat_actions_ui.dart';
import 'row_entrance.dart';

class ChatList extends StatefulWidget {
  const ChatList({
    super.key,
    required this.app,
    required this.selectedId,
    required this.onOpen,
    this.onDeleted,
    this.backgroundColor,
  });
  final YapApp app;

  /// The chat open in the wide layout's right pane (highlighted), or null.
  final String? selectedId;
  final ValueChanged<Conversation> onOpen;

  /// Called after a chat is deleted or left from a row, to clear a wide layout's open pane.
  final VoidCallback? onDeleted;

  /// Optional pane background colour (defaults to [YapColors.canvas]).
  final Color? backgroundColor;

  /// How long the skeleton shows before an empty list is taken as empty (offline, or no chats).
  static const Duration loadingLimit = Duration(seconds: 4);

  @override
  State<ChatList> createState() => _ChatListState();
}

class _ChatListState extends State<ChatList> {
  final _search = TextEditingController();
  String _query = '';
  ChatFilter _filter = ChatFilter.all;
  bool _introDone = false;
  bool _loadTimedOut = false;
  Timer? _loadTimer;

  YapApp get app => widget.app;

  @override
  void initState() {
    super.initState();
    _loadTimer = Timer(ChatList.loadingLimit, () {
      if (mounted) setState(() => _loadTimedOut = true);
    });
  }

  @override
  void dispose() {
    _loadTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final blocked = app.blockedUsernames;
    final everything = app.chatsFor(ChatFilter.all);
    final filtered = _filter == ChatFilter.all
        ? everything
        : filterChats(everything, _filter, app.settings);
    final requestCount = everything
        .where((c) => c.state == ConversationState.invited)
        .length;
    final visible = [
      for (final c in filtered)
        if (matchesSearch(c, _query, blocked: blocked)) c,
    ];
    final requests = [
      for (final c in visible)
        if (c.state == ConversationState.invited) c,
    ];
    final chats = [
      for (final c in visible)
        if (c.state != ConversationState.invited) c,
    ];
    final loading =
        everything.isEmpty && app.pendingLinks.isEmpty && !_loadTimedOut;
    final now = DateTime.now();
    final wide = ScreenClass.of(context) == ScreenClass.expanded;
    final bg = widget.backgroundColor ?? colors.canvas;

    // Lightweight item descriptors so ChatRow / GroupChatTile (and their actions) are built
    // lazily inside SliverChildBuilderDelegate only for visible rows.
    final entries = <_ListItem>[];
    final keyIndex = <Key, int>{};
    void add(_ListItem item) {
      keyIndex[item.key] = entries.length;
      entries.add(item);
    }

    for (final l in app.pendingLinks) {
      add(_LinkItem(ValueKey('link-${l.id}'), l));
    }
    if (requests.isNotEmpty) {
      add(const _HeaderItem(ValueKey('requests-header'), HomeStrings.messageRequests));
      for (final c in requests) {
        add(_RequestItem(ValueKey('req-${c.id}'), c));
      }
    }
    final hasPins = chats.any((c) => app.settings.prefOf(c.id).isPinned);
    var showedPinned = false;
    var showedRecent = false;
    for (final c in chats) {
      if (hasPins) {
        final pinned = app.settings.prefOf(c.id).isPinned;
        if (pinned && !showedPinned) {
          add(const _HeaderItem(ValueKey('pinned-header'), HomeStrings.pinnedChats));
          showedPinned = true;
        } else if (!pinned && !showedRecent) {
          add(const _HeaderItem(ValueKey('recent-header'), HomeStrings.recentChats));
          showedRecent = true;
        }
      }
      add(_ChatItem(ValueKey('chat-${c.id}'), c));
    }
    if (entries.isNotEmpty && !_introDone) {
      // Only the first batch of rows animates in; later rows appear at once.
      WidgetsBinding.instance.addPostFrameCallback((_) => _introDone = true);
    }

    final Widget body;
    if (loading) {
      body = SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, index) => const YapSkeletonRow(),
          childCount: 6,
        ),
      );
    } else if (entries.isEmpty) {
      body = SliverFillRemaining(
        hasScrollBody: false,
        child: _emptyFor(context, everything.isEmpty),
      );
    } else {
      body = SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, i) {
            final item = entries[i];
            final showDivider =
                i < entries.length - 1 && entries[i + 1] is! _HeaderItem;
            final Widget child = switch (item) {
              _LinkItem(:final link) => NewDeviceBanner(app: app, link: link),
              _HeaderItem(:final title) => YapSectionHeader(title: title),
              _RequestItem(:final conversation) => _entrance(
                i,
                conversation.isGroup
                    ? GroupInviteTile(
                        app: app,
                        conversation: conversation,
                        showDivider: showDivider,
                        ringColor: bg,
                        onOpen: () => widget.onOpen(conversation),
                      )
                    : _requestRow(
                        context,
                        conversation,
                        now,
                        showDivider: showDivider,
                      ),
              ),
              _ChatItem(:final conversation) => _entrance(
                i,
                conversation.isGroup
                    ? GroupChatTile(
                        app: app,
                        conversation: conversation,
                        selected: conversation.id == widget.selectedId,
                        wide: wide,
                        showDivider: showDivider,
                        ringColor: bg,
                        onTap: () => widget.onOpen(conversation),
                        onDeleted: widget.onDeleted,
                      )
                    : _chatRow(
                        context,
                        conversation,
                        now,
                        wide: wide,
                        showDivider: showDivider,
                      ),
              ),
            };
            return KeyedSubtree(key: item.key, child: child);
          },
          childCount: entries.length,
          findChildIndexCallback: (key) => keyIndex[key],
        ),
      );
    }

    return Scaffold(
      backgroundColor: bg,
      body: CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverAppBar(
            pinned: true,
            leadingWidth: YapSpace.sm + YapSpace.tapTarget,
            toolbarHeight: (MediaQuery.textScalerOf(context).scale(28) + YapSpace.xl).clamp(60.0, 104.0),
            backgroundColor: bg,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            automaticallyImplyLeading: false,
            centerTitle: false,
            leading: _AccountButton(app: app),
            actionsPadding: const EdgeInsets.only(right: YapSpace.sm),
            actions: [ComposeButton(app: app, onOpened: widget.onOpen)],
            titleSpacing: YapSpace.xs,
            title: Text(HomeStrings.title, style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
          ),
          SliverToBoxAdapter(child: _toolbar(context, requestCount)),
          SliverToBoxAdapter(
            child: ListenableBuilder(
              listenable: Listenable.merge([
                app.rootChanges,
                app.chatListChanges,
                app.device,
              ]),
              builder: (context, _) {
                final showPrompt =
                    app.phase == Phase.signedIn &&
                    app.recoveryKeyToShow == null &&
                    app.push.configLoaded &&
                    app.pushAvailable &&
                    !app.device.pushOnHere &&
                    !app.device.pushPromptDismissed &&
                    app.push.permission == PushPermission.prompt;
                if (!showPrompt) return const SizedBox.shrink();
                return _PushPromptBanner(app: app);
              },
            ),
          ),
          body,
          const SliverSafeArea(
            top: false,
            sliver: SliverToBoxAdapter(child: SizedBox(height: YapSpace.sm)),
          ),
        ],
      ),
    );
  }

  Widget _entrance(int index, Widget child) =>
      RowEntrance(index: index, enabled: !_introDone, child: child);

  Widget _chatRow(
    BuildContext context,
    Conversation c,
    DateTime now, {
    required bool wide,
    required bool showDivider,
  }) {
    final settings = app.settings;
    final pref = settings.prefOf(c.id);
    final last = lastVisibleMessage(c, blocked: app.blockedUsernames);
    final swipeActions = !wide && isTouchSwipePlatform
        ? chatActions(context, app, c, onDeleted: widget.onDeleted)
        : null;
    return ListenableBuilder(
      listenable: app.typingChanges(c.id),
      builder: (context, _) {
        final preview = chatPreview(c, blocked: app.blockedUsernames);
        return ChatRow(
          leading: YapAvatar(name: c.peer, size: 46, live: preview.typing),
          avatarSize: 46,
          showDivider: showDivider,
          title: c.title,
          preview: preview.text,
          previewIsTyping: preview.typing,
          time: last == null ? null : listTime(last.time, now),
          unread: c.unread,
          markedUnread: pref.markedUnread && c.unread == 0,
          pinned: pref.isPinned,
          muted: app.isMuted(c.id),
          delivery: last != null &&
                  last.mine &&
                  last.seq > 0 &&
                  last.sendStatus == MessageSendStatus.sent &&
                  !c.isGroup &&
                  !preview.typing
              ? receiptOf(c, last)
              : null,
          selected: c.id == widget.selectedId,
          onTap: () => widget.onOpen(c),
          swipeStart: swipeActions?.swipeStart ?? const [],
          swipeEnd: swipeActions?.swipeEnd ?? const [],
          menuBuilder: () =>
              chatActions(context, app, c, onDeleted: widget.onDeleted).menu,
          menuLabel: HomeStrings.moreActions(c.title),
        );
      },
    );
  }

  Widget _requestRow(
    BuildContext context,
    Conversation c,
    DateTime now, {
    required bool showDivider,
  }) {
    final last = lastVisibleMessage(c, blocked: app.blockedUsernames);
    return ChatRow(
      leading: YapAvatar(name: c.peer, size: 46),
      avatarSize: 46,
      showDivider: showDivider,
      title: c.title,
      preview: last?.summary ?? HomeStrings.wantsToChat,
      time: last == null ? null : listTime(last.time, now),
      onTap: () => widget.onOpen(c),
      trailing: requestButtons(context, app, c),
      menuBuilder: () => requestMenu(context, app, c),
      menuLabel: HomeStrings.moreActions(c.title),
    );
  }

  Widget _toolbar(BuildContext context, int requestCount) {
    final colors = context.yap;
    final filters = [
      (ChatFilter.all, ChatActionStrings.filterAll, 0),
      (ChatFilter.unread, ChatActionStrings.filterUnread, 0),
      (ChatFilter.groups, ChatActionStrings.filterGroups, 0),
      (ChatFilter.requests, ChatActionStrings.filterRequests, requestCount),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        YapSpace.gutter,
        0,
        YapSpace.gutter,
        YapSpace.sm,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (app.link != RealtimeStatus.online) ...[
            _StatusPill(status: app.link),
            const SizedBox(height: YapSpace.sm),
          ],
          ListenableBuilder(
            listenable: app.rootChanges,
            builder: (context, _) {
              if (!app.multiTabConflict) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(bottom: YapSpace.sm),
                child: _MultiTabBanner(
                  onTakeOver: () => unawaited(app.takeOverSession()),
                ),
              );
            },
          ),
          TextField(
            controller: _search,
            onChanged: (v) => setState(() => _query = v),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: HomeStrings.searchHint,
              prefixIcon: Icon(Icons.search, color: colors.textMuted),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: HomeStrings.clearSearch,
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _search.clear();
                        setState(() => _query = '');
                      },
                    ),
              isDense: true,
              filled: true,
              fillColor: colors.surfaceRaised,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: YapSpace.lg,
                vertical: YapSpace.md,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(YapRadius.pill),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(YapRadius.pill),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(YapRadius.pill),
                borderSide: BorderSide(color: colors.accent, width: 1.5),
              ),
            ),
          ),
          const SizedBox(height: YapSpace.sm),
          Wrap(
            spacing: YapSpace.xs,
            runSpacing: YapSpace.xs,
            children: [
              for (final (filter, label, count) in filters)
                ChoiceChip(
                  labelPadding: const EdgeInsets.symmetric(horizontal: YapSpace.xs),
                  label: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(label),
                      if (count > 0) ...[
                        const SizedBox(width: YapSpace.xs),
                        PillBadge(label: '$count'),
                      ],
                    ],
                  ),
                  selected: _filter == filter,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _filter = filter),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _emptyFor(BuildContext context, bool noChatsAtAll) {
    if (_query.trim().isNotEmpty) {
      return YapEmptyState(
        icon: Icons.search_off,
        title: HomeStrings.noSearchTitle,
        message: HomeStrings.noSearchResults(_query.trim()),
      );
    }
    if (_filter != ChatFilter.all) {
      final (title, message, icon) = switch (_filter) {
        ChatFilter.unread => (
          HomeStrings.emptyUnread,
          HomeStrings.emptyUnreadMessage,
          Icons.mark_chat_read_outlined,
        ),
        ChatFilter.groups => (
          HomeStrings.emptyGroups,
          HomeStrings.emptyGroupsMessage,
          Icons.groups_outlined,
        ),
        _ => (
          HomeStrings.emptyRequests,
          HomeStrings.emptyRequestsMessage,
          Icons.inbox_outlined,
        ),
      };
      return YapEmptyState(icon: icon, title: title, message: message);
    }
    return YapEmptyState(
      scene: YapScene.chats,
      title: HomeStrings.emptyTitle,
      message: HomeStrings.emptyMessage,
      action: noChatsAtAll
          ? FilledButton.icon(
              onPressed: () =>
                  startNewMessage(context, app, onOpened: widget.onOpen),
              icon: const Icon(Icons.edit_square),
              label: const Text(HomeStrings.startAChat),
            )
          : null,
    );
  }
}

/// The account button at the top left: the avatar, opening the account menu. The items are the
/// ones the old overflow menu had.
class _AccountButton extends StatelessWidget {
  const _AccountButton({required this.app});
  final YapApp app;

  @override
  Widget build(BuildContext context) {
    final name = app.username ?? HomeStrings.appName;
    return Padding(
      padding: const EdgeInsets.only(left: YapSpace.sm),
      child: Center(
        child: PopupMenuButton<String>(
          tooltip: HomeStrings.accountTooltip,
          padding: EdgeInsets.zero,
          style: IconButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: const Size(YapSpace.tapTarget, YapSpace.tapTarget),
          ),
          onSelected: (v) {
            if (v == 'logout') app.logout();
            if (v == 'previews') _toggleLinkPreviews(context, app);
            if (v == 'devices') {
              Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => DevicesScreen(app: app)),
              );
            }
            if (v == 'settings') {
              Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => SettingsScreen(app: app)),
              );
            }
          },
          icon: Badge(
            isLabelVisible: app.pendingLinks.isNotEmpty,
            child: ExcludeSemantics(child: YapAvatar(name: name, size: 34)),
          ),
          itemBuilder: (_) => [
          const PopupMenuItem(
            value: 'settings',
            child: Text(SettingsStrings.menuEntry),
          ),
          PopupMenuItem(
            value: 'devices',
            child: Text(
              app.pendingLinks.isEmpty
                  ? HomeStrings.menuDevices
                  : HomeStrings.menuDevicesWaiting(app.pendingLinks.length),
            ),
          ),
          PopupMenuItem(
            value: 'previews',
            child: Text(
              app.linkPreviews
                  ? HomeStrings.menuPreviewsOn
                  : HomeStrings.menuPreviewsOff,
            ),
          ),
          const PopupMenuItem(
            value: 'logout',
            child: Text(HomeStrings.menuLogOut),
          ),
        ],
        ),
      ),
    );
  }
}

/// Dismissible opt-in prompt shown once near the top of the chat list when push is available
/// on this device and OS permission has not yet been requested.
class _PushPromptBanner extends StatefulWidget {
  const _PushPromptBanner({required this.app});
  final YapApp app;

  @override
  State<_PushPromptBanner> createState() => _PushPromptBannerState();
}

class _PushPromptBannerState extends State<_PushPromptBanner> {
  bool _busy = false;

  void _turnOn() {
    if (_busy) return;
    setState(() => _busy = true);
    unawaited(_runEnable());
  }

  Future<void> _runEnable() async {
    final app = widget.app;
    PushResult result;
    try {
      result = await app.enablePush();
    } catch (_) {
      result = PushResult.failed;
    }
    if (result == PushResult.declined) {
      await app.device.setPushPromptDismissed(true);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    final message = switch (result) {
      PushResult.blocked => NotificationsStrings.blocked,
      PushResult.declined => NotificationsStrings.declined,
      PushResult.failed => NotificationsStrings.failed,
      _ => null,
    };
    if (message != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        YapSpace.md,
        YapSpace.xs,
        YapSpace.md,
        YapSpace.sm,
      ),
      child: Card(
        color: colors.accentSoft,
        child: Padding(
          padding: const EdgeInsets.all(YapSpace.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(
                      Icons.notifications_outlined,
                      color: colors.onAccentSoft,
                    ),
                  ),
                  const SizedBox(width: YapSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          NotificationsStrings.promptTitle,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: colors.onAccentSoft,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: YapSpace.xxs),
                        Text(
                          NotificationsStrings.promptSubtitle,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onAccentSoft,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: YapSpace.sm),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: YapSpace.sm,
                runSpacing: YapSpace.xs,
                children: [
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => unawaited(widget.app.device.setPushPromptDismissed(true)),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onAccentSoft,
                    ),
                    child: const Text(NotificationsStrings.promptDismiss),
                  ),
                  FilledButton(
                    onPressed: _busy ? null : _turnOn,
                    child: const Text(NotificationsStrings.promptAction),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Calm inline banner shown when another browser tab holds the active MLS lock.
class _MultiTabBanner extends StatelessWidget {
  const _MultiTabBanner({required this.onTakeOver});
  final VoidCallback onTakeOver;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(
        YapSpace.md,
        YapSpace.xs,
        YapSpace.xs,
        YapSpace.xs,
      ),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(YapRadius.md),
        border: Border.all(color: c.divider),
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                'Yappitron is open in another tab.',
                style: theme.textTheme.bodySmall?.copyWith(color: c.text),
              ),
            ),
          ),
          TextButton(
            onPressed: onTakeOver,
            child: const Text('Use here'),
          ),
        ],
      ),
    );
  }
}

/// Shown only while the app is not connected: calm, with the dot in the state's colour.
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status});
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
      liveRegion: true,
      label: label,
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: YapSpace.sm + 2,
            vertical: YapSpace.xs,
          ),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(YapRadius.pill),
            border: Border.all(color: color.withValues(alpha: 0.30)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(shape: BoxShape.circle, color: color),
              ),
              const SizedBox(width: YapSpace.sm),
              Text(
                label,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: colors.text,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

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
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text(SettingsStrings.previewsKeepOff),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text(SettingsStrings.previewsTurnOn),
        ),
      ],
    ),
  );
  if (ok == true) await app.setLinkPreviews(true);
}

sealed class _ListItem {
  const _ListItem(this.key);
  final Key key;
}

final class _LinkItem extends _ListItem {
  const _LinkItem(super.key, this.link);
  final PendingLink link;
}

final class _HeaderItem extends _ListItem {
  const _HeaderItem(super.key, this.title);
  final String title;
}

final class _RequestItem extends _ListItem {
  const _RequestItem(super.key, this.conversation);
  final Conversation conversation;
}

final class _ChatItem extends _ListItem {
  const _ChatItem(super.key, this.conversation);
  final Conversation conversation;
}
