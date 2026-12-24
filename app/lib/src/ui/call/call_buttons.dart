// The voice and video call buttons in a chat's header. They appear only when this server runs
// calls and the chat can take one (accepted, not read-only).

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../strings/calls.dart';
import 'call_actions.dart';

class CallHeaderActions extends StatelessWidget {
  const CallHeaderActions({
    super.key,
    required this.app,
    required this.conversation,
  });

  final YapApp app;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    if (!app.callsEnabled || c.stale || c.state != ConversationState.joined || (!c.isGroup && app.isBlocked(c.peer))) {
      return const SizedBox.shrink();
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
  }
}
