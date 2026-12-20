// Opens the chat a notification was tapped for. The id waits in app.push.pendingOpen until the
// person is signed in and the chat is in the list (the sync may still be running), and is dropped
// after a while if the chat never shows up.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../state/app_state.dart';
import 'call/call_picker.dart' show yapNavigatorKey;
import 'chat_screen.dart';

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
    widget.app.push.pendingOpen.addListener(_check);
    widget.app.addListener(_check);
    // An app opened by a notification may have received its pending chat before this widget mounted.
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _check(); });
  }

  @override
  void dispose() {
    widget.app.push.pendingOpen.removeListener(_check);
    widget.app.removeListener(_check);
    _giveUp?.cancel();
    super.dispose();
  }

  void _check() {
    final app = widget.app;
    final id = app.push.pendingOpen.value;
    if (id == null || app.phase != Phase.signedIn) return;
    if (app.conversation(id) == null) {
      _giveUp ??= Timer(const Duration(seconds: 20), () => app.push.pendingOpen.value = null);
      return;
    }
    _giveUp?.cancel();
    _giveUp = null;
    app.push.pendingOpen.value = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || app.phase != Phase.signedIn) return;
      yapNavigatorKey.currentState?.push(MaterialPageRoute<void>(
        builder: (_) => ChatScreen(app: app, conversationId: id),
      ));
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
