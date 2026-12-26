import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../state/app_state.dart';
import '../state/models.dart';
import 'auth_layout.dart';
import 'chat_screen.dart';
import 'home/chat_list.dart';
import 'home/compose.dart';
import 'link_screen.dart';
import 'settings/profile_link.dart';
import 'shell_nav.dart';
import 'strings/home.dart';
import 'theme/theme.dart';
import 'web_url.dart';

/// The home screen: the chat list. On phones it is one screen and a chat opens over it. From 840 dp
/// it is two panes: the list (360 dp) and the open chat.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.app});
  final YapApp app;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String? _selected;
  bool _recoveryDialogOpen = false;
  String? _invite;
  late Listenable _listenable;
  StreamSubscription<Uri>? _linkSub;

  YapApp get app => widget.app;

  @override
  void initState() {
    super.initState();
    _listenable = Listenable.merge([app.chatListChanges, app.rootChanges]);
    registerWideChatOpener(app, _openInWideShell);
    _invite = kIsWeb ? inviteUsername(Uri.base) : null;
    if (!kIsWeb) _initNativeLinks();
  }

  @override
  void didUpdateWidget(HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) {
      unregisterWideChatOpener(oldWidget.app, _openInWideShell);
      registerWideChatOpener(widget.app, _openInWideShell);
      _listenable = Listenable.merge([
        widget.app.chatListChanges,
        widget.app.rootChanges,
      ]);
    }
  }

  @override
  void dispose() {
    unregisterWideChatOpener(app, _openInWideShell);
    _linkSub?.cancel();
    super.dispose();
  }

  void _initNativeLinks() {
    try {
      final links = AppLinks();
      unawaited(
        links.getInitialLink().then((uri) {
          if (uri != null) _handleIncomingUri(uri);
        }).catchError((Object _) {}),
      );
      _linkSub = links.uriLinkStream.listen(
        _handleIncomingUri,
        onError: (Object _) {},
      );
    } catch (_) {
      // Platform channel unavailable (for example in widget tests).
    }
  }

  void _handleIncomingUri(Uri uri) {
    final who = inviteUsername(uri);
    if (who == null || !mounted) return;
    if (app.recoveryKeyToShow != null) {
      setState(() => _invite = who);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      startNewMessage(
        context,
        app,
        initialUsername: who,
        onOpened: (c) => _open(c, _isWide(context)),
      );
    });
  }

  bool _isWide(BuildContext context) =>
      ScreenClass.of(context) == ScreenClass.expanded;

  bool _openInWideShell(String id) {
    if (!mounted || !_isWide(context)) return false;
    Navigator.of(context).popUntil((r) => r.isFirst);
    setState(() => _selected = id);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _listenable,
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
        final invite = _invite;
        if (key == null && invite != null) {
          _invite = null;
          if (kIsWeb) clearWebInvitePath();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              startNewMessage(
                context,
                app,
                initialUsername: invite,
                onOpened: (c) => _open(c, _isWide(context)),
              );
            }
          });
        }
        final wide = _isWide(context);
        final list = ChatList(
          app: app,
          selectedId: wide ? _selected : null,
          onOpen: (c) => _open(c, wide),
          onDeleted: () {
            final deleted = app.pendingDelete?.conversationId;
            if (mounted && deleted != null && _selected == deleted) {
              setState(() => _selected = null);
            }
          },
        );
        if (!wide) return list;
        // A chat waiting out its undo window is hidden from the list, so its pane is cleared too.
        final pending = app.pendingDelete?.conversationId;
        final selectedId = _selected == pending ? null : _selected;
        final candidate = selectedId == null ? null : app.conversation(selectedId);
        final selected = candidate == null || isChatDeleted(candidate, app.settings.prefOf(candidate.id), blocked: app.blockedUsernames)
            ? null : candidate;
        return Scaffold(
          body: Row(
            children: [
              SizedBox(width: YapLayout.listPaneWidth, child: list),
              const VerticalDivider(width: 1),
              Expanded(
                child: selected == null
                    ? const _SelectChatPane()
                    : ChatScreen(
                        key: ValueKey(selected.id),
                        app: app,
                        conversationId: selected.id,
                        embedded: true,
                      ),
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
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(app: app, conversationId: c.id),
        ),
      );
    }
  }
}

/// The calm detail pane of the wide layout, before a chat is picked.
class _SelectChatPane extends StatelessWidget {
  const _SelectChatPane();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(YapSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const YapWordmark(),
            const SizedBox(height: YapSpace.xxl),
            Text(HomeStrings.selectChat, style: theme.textTheme.titleMedium),
            const SizedBox(height: YapSpace.sm),
            Text(
              HomeStrings.selectChatMessage,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: context.yap.textMuted,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

/// Whether this build runs on a touch-first platform (used for composer behaviour).
bool get isTouchPlatform =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;
