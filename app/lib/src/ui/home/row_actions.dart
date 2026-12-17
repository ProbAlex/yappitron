// The actions on a chat row (pin, read, mute, delete) and on a message request (accept, decline,
// block). The swipe panels, the row menu and the tests all use these, so each action is written once.
// The state calls are the existing ones on YapApp; the confirmations use the strings in chat_actions.dart.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../strings/chat_actions.dart';
import '../strings/home.dart';
import '../theme/theme.dart';
import '../theme/yap_sheet.dart';
import 'swipe_row.dart';

/// The mute durations on offer, in the order the sheet shows them.
enum MuteFor { hour, eightHours, day, week, forever }

Duration? muteDuration(MuteFor f) => switch (f) {
  MuteFor.hour => const Duration(hours: 1),
  MuteFor.eightHours => const Duration(hours: 8),
  MuteFor.day => const Duration(days: 1),
  MuteFor.week => const Duration(days: 7),
  MuteFor.forever => null,
};

/// The swipe actions for a chat: start (swipe right) is pin and read, end (swipe left) is mute and
/// delete. The row menu shows all four.
({List<ChatRowAction> start, List<ChatRowAction> end}) chatRowActions(
  BuildContext context,
  YapApp app,
  Conversation c,
) {
  final pinned = app.settings.prefOf(c.id).isPinned;
  final unread = isUnreadChat(c, app.settings);
  final muted = app.isMuted(c.id);
  final pin = ChatRowAction(
    label: pinned ? ChatActionStrings.unpin : ChatActionStrings.pin,
    icon: pinned ? Icons.push_pin : Icons.push_pin_outlined,
    onPressed: () => pinned ? app.unpinChat(c.id) : app.pinChat(c.id),
  );
  final read = ChatRowAction(
    label: unread ? ChatActionStrings.markRead : ChatActionStrings.markUnread,
    icon: unread
        ? Icons.mark_chat_read_outlined
        : Icons.mark_chat_unread_outlined,
    onPressed: () => unread ? app.markRead(c) : app.markChatUnread(c.id),
  );
  final mute = ChatRowAction(
    label: muted ? ChatActionStrings.unmute : ChatActionStrings.muteTitle,
    icon: muted ? Icons.notifications_none : Icons.notifications_off_outlined,
    onPressed: () =>
        muted ? app.unmuteChat(c.id) : showMuteSheet(context, app, c),
  );
  final delete = ChatRowAction(
    label: c.isGroup
        ? HomeStrings.leaveShort
        : ChatActionStrings.deleteConfirmAction,
    icon: Icons.delete_outline,
    destructive: true,
    onPressed: () => confirmAndDeleteChat(context, app, c),
  );
  return (start: [pin, read], end: [mute, delete]);
}

/// The row menu for a chat: pin, read, mute, delete.
List<ChatRowAction> chatMenuFrom(
  ({List<ChatRowAction> start, List<ChatRowAction> end}) a,
) => [...a.start, ...a.end];

/// Accept, decline and (for a person, not a group) block, for a message request.
List<ChatRowAction> requestMenu(
  BuildContext context,
  YapApp app,
  Conversation c,
) => [
  ChatRowAction(
    label: HomeStrings.acceptAction,
    icon: Icons.check,
    onPressed: () => runRequestAction(context, () => app.accept(c)),
  ),
  ChatRowAction(
    label: HomeStrings.declineAction,
    icon: Icons.close,
    onPressed: () => runRequestAction(context, () => app.decline(c)),
  ),
  if (!c.isGroup)
    ChatRowAction(
      label: HomeStrings.blockAction,
      icon: Icons.block,
      destructive: true,
      onPressed: () => confirmAndBlock(context, app, c),
    ),
];

/// Runs a request action; a server refusal is shown as a SnackBar.
Future<void> runRequestAction(
  BuildContext context,
  Future<void> Function() action,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await action();
  } on ApiException catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(e.message)));
  }
}

/// The duration choice for a mute. The chosen duration is written to the synced chat state.
Future<void> showMuteSheet(
  BuildContext context,
  YapApp app,
  Conversation c,
) async {
  final choice = await YapSheet.show<MuteFor>(
    context,
    builder: (sheetContext) => _MuteChoices(name: c.title),
  );
  if (choice == null) return;
  await app.muteChat(c.id, muteDuration(choice));
}

/// Asks, then deletes the chat for me. A toast offers Undo for the undo window.
Future<void> confirmAndDeleteChat(
  BuildContext context,
  YapApp app,
  Conversation c,
) async {
  final ok = await YapSheet.show<bool>(
    context,
    builder: (sheetContext) => _Confirm(
      message: c.isGroup
          ? ChatActionStrings.groupDeleteConfirm
          : ChatActionStrings.deleteConfirm(c.title),
      action: c.isGroup
          ? ChatActionStrings.groupDeleteAction
          : ChatActionStrings.deleteConfirmAction,
      destructive: true,
    ),
  );
  if (ok != true || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final id = c.id;
  await app.deleteChat(id);
  messenger
    ?..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: const Text(ChatActionStrings.chatDeleted),
        duration: app.deleteUndoWindow,
        action: SnackBarAction(
          label: ChatActionStrings.undo,
          onPressed: () {
            // Undo takes back the chat that is waiting; a later delete may have replaced it.
            if (app.pendingDelete?.conversationId == id) app.undoDeleteChat();
          },
        ),
      ),
    );
}

/// Asks, then blocks the person (the chat stays; see the chat's own delete).
Future<void> confirmAndBlock(
  BuildContext context,
  YapApp app,
  Conversation c,
) async {
  final ok = await YapSheet.show<bool>(
    context,
    builder: (sheetContext) => _Confirm(
      message: ChatActionStrings.blockConfirm(c.peer),
      action: ChatActionStrings.blockAction,
      destructive: true,
    ),
  );
  if (ok != true || !context.mounted) return;
  await runRequestAction(context, () => app.blockUser(c.peer));
}

class _Confirm extends StatelessWidget {
  const _Confirm({
    required this.message,
    required this.action,
    this.destructive = false,
  });
  final String message;
  final String action;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        YapSpace.xl,
        YapSpace.lg,
        YapSpace.xl,
        YapSpace.xl,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(message, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: YapSpace.xl),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text(HomeStrings.cancel),
                ),
              ),
              const SizedBox(width: YapSpace.md),
              Expanded(
                child: FilledButton(
                  style: destructive
                      ? FilledButton.styleFrom(
                          backgroundColor: c.danger,
                          foregroundColor: c.onDanger,
                        )
                      : null,
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(action),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MuteChoices extends StatelessWidget {
  const _MuteChoices({required this.name});
  final String name;

  @override
  Widget build(BuildContext context) {
    final items = [
      (MuteFor.hour, ChatActionStrings.mute1Hour),
      (MuteFor.eightHours, ChatActionStrings.mute8Hours),
      (MuteFor.day, ChatActionStrings.mute1Day),
      (MuteFor.week, ChatActionStrings.mute1Week),
      (MuteFor.forever, ChatActionStrings.muteForever),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: YapSpace.md, bottom: YapSpace.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              YapSpace.xl,
              0,
              YapSpace.xl,
              YapSpace.sm,
            ),
            child: Text(
              '${ChatActionStrings.muteTitle} $name',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          for (final (value, label) in items)
            ListTile(
              title: Text(label),
              minVerticalPadding: YapSpace.md,
              onTap: () => Navigator.pop(context, value),
            ),
        ],
      ),
    );
  }
}

/// Accept and decline, drawn as two small round buttons at the end of a request row.
Widget requestButtons(BuildContext context, YapApp app, Conversation c) {
  final colors = context.yap;
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton(
        tooltip: HomeStrings.declineTooltip(c.title),
        icon: const Icon(Icons.close),
        onPressed: () => runRequestAction(context, () => app.decline(c)),
      ),
      IconButton.filled(
        tooltip: HomeStrings.acceptTooltip(c.title),
        style: IconButton.styleFrom(
          backgroundColor: colors.accent,
          foregroundColor: colors.onAccent,
        ),
        icon: const Icon(Icons.check),
        onPressed: () => runRequestAction(context, () => app.accept(c)),
      ),
    ],
  );
}
