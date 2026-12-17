// The compose button in the Chats header and the two flows it opens. startNewMessage is the one
// place the "New message" action is wired: a later change swaps the new-message sheet in here and
// nothing else in the list changes.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../chat_screen.dart';
import '../groups/new_group_screen.dart';
import '../strings/home.dart';

/// Starts a new message with someone. [onOpened] shows the new chat (the wide layout selects it in
/// the right pane); without it the chat opens as a new screen.
Future<void> startNewMessage(
  BuildContext context,
  YapApp app, {
  ValueChanged<Conversation>? onOpened,
}) async {
  final peer = await showDialog<String>(
    context: context,
    builder: (dialogContext) => const _NewChatDialog(),
  );
  if (peer == null || peer.trim().isEmpty || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final id = await app.startConversation(peer);
    final c = app.conversation(id);
    if (c != null && context.mounted) _showChat(context, app, c, onOpened);
  } on ApiException catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(e.message)));
  }
}

/// Asks for a username. Owns its controller, so the field is never used after it is disposed.
class _NewChatDialog extends StatefulWidget {
  const _NewChatDialog();

  @override
  State<_NewChatDialog> createState() => _NewChatDialogState();
}

class _NewChatDialogState extends State<_NewChatDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text(HomeStrings.newChatTitle),
      content: TextField(
        controller: _controller,
        autofocus: true,
        autocorrect: false,
        decoration: const InputDecoration(labelText: HomeStrings.usernameLabel),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text(HomeStrings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text(HomeStrings.startChat),
        ),
      ],
    );
  }
}

/// Starts a group (the group screen returns the new id). Opens it when it is made.
Future<void> startNewGroup(
  BuildContext context,
  YapApp app, {
  ValueChanged<Conversation>? onOpened,
}) async {
  final id = await Navigator.of(context).push<String>(
    MaterialPageRoute<String>(builder: (_) => NewGroupScreen(app: app)),
  );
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

/// The compose button: a pencil-square icon that opens "New message" and "New group".
class ComposeButton extends StatelessWidget {
  const ComposeButton({super.key, required this.app, this.onOpened});
  final YapApp app;
  final ValueChanged<Conversation>? onOpened;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<_Compose>(
      tooltip: HomeStrings.composeTooltip,
      icon: const Icon(Icons.edit_square),
      onSelected: (choice) => switch (choice) {
        _Compose.message => startNewMessage(context, app, onOpened: onOpened),
        _Compose.group => startNewGroup(context, app, onOpened: onOpened),
      },
      itemBuilder: (_) => const [
        PopupMenuItem(
          value: _Compose.message,
          child: Text(HomeStrings.menuNewMessage),
        ),
        PopupMenuItem(
          value: _Compose.group,
          child: Text(HomeStrings.menuNewGroup),
        ),
      ],
    );
  }
}

enum _Compose { message, group }
