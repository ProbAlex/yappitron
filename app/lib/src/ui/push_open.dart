// Opens the chat a notification was tapped for. The id waits in app.push.pendingOpen until the
// person is signed in and the chat is in the list (the sync may still be running), and is dropped
// after a while if the chat never shows up.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../state/app_state.dart';
import 'call/call_picker.dart' show yapNavigatorKey;
import 'chat_screen.dart';
import 'shell_nav.dart';
import 'web_history.dart';

class PushOpenHandler extends StatefulWidget {
  const PushOpenHandler({super.key, required this.app, required this.child});
  final YapApp app;
  final Widget child;

  @override
  State<PushOpenHandler> createState() => _PushOpenHandlerState();
}

class _PushOpenHandlerState extends State<PushOpenHandler> {
  Timer? _giveUp;

  @override
  void initState() {
    super.initState();
    _attach(widget.app);
    // An app opened by a notification may have received its pending chat before this widget mounted.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _check();
    });
  }

  @override
  void didUpdateWidget(PushOpenHandler oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) {
      _detach(oldWidget.app);
      _attach(widget.app);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _check();
      });
    }
  }

  void _attach(YapApp app) {
    app.push.pendingOpen.addListener(_check);
    app.chatListChanges.addListener(_check);
    app.rootChanges.addListener(_check);
  }

  void _detach(YapApp app) {
    app.push.pendingOpen.removeListener(_check);
    app.chatListChanges.removeListener(_check);
    app.rootChanges.removeListener(_check);
  }

  @override
  void dispose() {
    _detach(widget.app);
    _giveUp?.cancel();
    super.dispose();
  }

  void _check() {
    final app = widget.app;
    final id = app.push.pendingOpen.value;
    if (id == null || app.phase != Phase.signedIn) return;
    if (app.conversation(id) == null) {
      _giveUp ??= Timer(
        const Duration(seconds: 20),
        () => app.push.pendingOpen.value = null,
      );
      return;
    }
    _giveUp?.cancel();
    _giveUp = null;
    app.push.pendingOpen.value = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || app.phase != Phase.signedIn) return;
      if (app.callsEnabled) {
        unawaited(app.refreshActiveCall(id));
      }
      if (app.openConversationId == id) return;
      if (openConversationInShell(app, id)) return;
      final nav = yapNavigatorKey.currentState;
      if (nav != null) {
        pushWebRouteState();
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => ChatScreen(app: app, conversationId: id),
          ),
        );
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
