// The compose button in the Chats header and the one flow it opens. startNewMessage is the single
// place "New message" is wired: the sheet (ui/new_message) makes a direct chat or a group, and
// this opens the chat it made.

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../chat_screen.dart';
import '../new_message/new_message_actions.dart';
import '../new_message/new_message_sheet.dart';
import '../strings/home.dart';

/// Opens the "New message" sheet. When a chat or group is sent to, it is opened: [onOpened] shows
/// it in the right pane on wide layouts; without it the chat opens as a new screen.
Future<void> startNewMessage(
  BuildContext context,
  YapApp app, {
  ValueChanged<Conversation>? onOpened,
  String? initialUsername,
}) async {
  final id = await showNewMessageSheet(context, YapNewMessageActions(app), initialUsername: initialUsername);
  if (id == null || !context.mounted) return;
  final c = app.conversation(id);
  if (c != null) _showChat(context, app, c, onOpened);
}

void _showChat(
  BuildContext context,
  YapApp app,
  Conversation c,
  ValueChanged<Conversation>? onOpened,
) {
  if (onOpened != null) {
    onOpened(c);
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ChatScreen(app: app, conversationId: c.id),
    ),
  );
}

/// The compose button: a pencil-square icon that opens the "New message" sheet.
class ComposeButton extends StatelessWidget {
  const ComposeButton({super.key, required this.app, this.onOpened});
  final YapApp app;
  final ValueChanged<Conversation>? onOpened;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: HomeStrings.composeTooltip,
      icon: const Icon(Icons.edit_square),
      onPressed: () => startNewMessage(context, app, onOpened: onOpened),
    );
  }
}
