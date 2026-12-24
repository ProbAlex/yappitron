// The voice and video call buttons in a chat's header. They appear only when this server runs
// calls and the chat can take one (accepted, not read-only). When a call is already going on in
// the chat, they become one Join call button instead of starting a new call.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../strings/calls.dart';
import '../theme/theme.dart';
import 'call_actions.dart';

/// How often the header checks for an ongoing call while the chat is open and this device is not
/// in a call.
const Duration _activeCallPollInterval = Duration(seconds: 10);

class CallHeaderActions extends StatefulWidget {
  const CallHeaderActions({
    super.key,
    required this.app,
    required this.conversation,
  });

  final YapApp app;
  final Conversation conversation;

  @override
  State<CallHeaderActions> createState() => _CallHeaderActionsState();
}

class _CallHeaderActionsState extends State<CallHeaderActions> {
  Timer? _poll;
  bool _polling = false;

  bool get _canCall {
    final app = widget.app;
    final c = widget.conversation;
    return app.callsEnabled &&
        !c.stale &&
        c.state == ConversationState.joined &&
        (c.isGroup || !app.isBlocked(c.peer));
  }

  @override
  void initState() {
    super.initState();
    widget.app.addListener(_onAppChanged);
    _syncPolling();
  }

  @override
  void didUpdateWidget(CallHeaderActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) {
      oldWidget.app.removeListener(_onAppChanged);
      widget.app.addListener(_onAppChanged);
    }
    if (oldWidget.conversation.id != widget.conversation.id) {
      _polling = false;
      _poll?.cancel();
      _poll = null;
    }
    _syncPolling();
  }

  @override
  void dispose() {
    widget.app.removeListener(_onAppChanged);
    _poll?.cancel();
    super.dispose();
  }

  void _onAppChanged() => _syncPolling();

  void _syncPolling() {
    final shouldPoll = _canCall && widget.app.activeCall == null;
    if (!shouldPoll) {
      _polling = false;
      _poll?.cancel();
      _poll = null;
      return;
    }
    if (!_polling) {
      _polling = true;
      unawaited(widget.app.refreshActiveCall(widget.conversation.id));
    }
    _poll ??= Timer.periodic(_activeCallPollInterval, (_) {
      if (!mounted) return;
      unawaited(widget.app.refreshActiveCall(widget.conversation.id));
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.app,
      builder: (context, _) {
        if (!_canCall) return const SizedBox.shrink();
        final app = widget.app;
        final c = widget.conversation;
        final ongoing = app.ongoingCallFor(c.id);
        if (ongoing != null && app.activeCall == null) {
          final colors = context.yap;
          final maxButtonWidth = (MediaQuery.sizeOf(context).width -
                  (YapSpace.tapTarget * 3 + YapSpace.xl))
              .clamp(YapSpace.tapTarget * 2, double.infinity)
              .toDouble();
          return ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxButtonWidth),
            child: FilledButton(
              key: const ValueKey('join-call'),
              onPressed: () => joinOngoingCallFromUi(
                context,
                app,
                c,
                callId: ongoing.callId,
              ),
              style: FilledButton.styleFrom(
                backgroundColor: colors.accentSoft,
                foregroundColor: colors.onAccentSoft,
                minimumSize: const Size(0, YapSpace.tapTarget),
                padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: Theme.of(context).textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.call, size: 18),
                  SizedBox(width: YapSpace.xxs),
                  Flexible(
                    child: Text(
                      CallText.joinCall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      softWrap: false,
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: CallText.voiceCall,
              icon: const Icon(Icons.call_outlined),
              onPressed: () => startCallFromUi(context, app, c, video: false),
            ),
            IconButton(
              tooltip: CallText.videoCall,
              icon: const Icon(Icons.videocam_outlined),
              onPressed: () => startCallFromUi(context, app, c, video: true),
            ),
          ],
        );
      },
    );
  }
}
