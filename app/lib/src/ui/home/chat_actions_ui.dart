// The actions on a chat row and on a message request. The swipe panels, the row's action menu and
// the keyboard all use these, so each action is written once. Every action calls the same state
// method on YapApp; the confirmations use the copy in chat_actions.dart.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../moderation/report_sheet.dart';
import '../settings/chat_settings_sheet.dart';
import '../strings/chat_actions.dart';
import '../strings/home.dart';
import '../strings/menu.dart';
import '../strings/moderation.dart';
import '../theme/theme.dart';
import '../theme/yap_sheet.dart';
import '../widgets/action_menu.dart';

/// The mute durations on offer, in the order the sheet shows them.
enum MuteFor { hour, eightHours, day, week, forever }

Duration? muteDuration(MuteFor f) => switch (f) {
  MuteFor.hour => const Duration(hours: 1),
  MuteFor.eightHours => const Duration(hours: 8),
  MuteFor.day => const Duration(days: 1),
  MuteFor.week => const Duration(days: 7),
  MuteFor.forever => null,
};

/// What a chat row offers: the swipe panels (start: swipe right, end: swipe left) and the menu.
typedef ChatActionSet = ({List<YapMenuAction> swipeStart, List<YapMenuAction> swipeEnd, List<YapMenuEntry> menu});

/// The actions for a chat. Groups get "Leave group" in place of "Delete chat". A direct chat gets
/// Block, or Unblock when the person is already blocked.
ChatActionSet chatActions(BuildContext context, YapApp app, Conversation c, {VoidCallback? onDeleted}) {
  final pinned = app.settings.prefOf(c.id).isPinned;
  final unread = isUnreadChat(c, app.settings);
  final muted = app.isMuted(c.id);
  final pin = YapMenuAction(
    label: pinned ? ChatActionStrings.unpin : ChatActionStrings.pin,
    icon: pinned ? Icons.push_pin : Icons.push_pin_outlined,
    onTap: () {
      unawaited(runChatAction(context, () => pinned ? app.unpinChat(c.id) : app.pinChat(c.id)));
    },
  );
  final read = YapMenuAction(
    label: unread ? ChatActionStrings.markRead : ChatActionStrings.markUnread,
    icon: unread ? Icons.mark_chat_read_outlined : Icons.mark_chat_unread_outlined,
    onTap: () {
      unawaited(runChatAction(context, () async {
        if (unread) {
          app.markRead(c);
        } else {
          await app.markChatUnread(c.id);
        }
      }));
    },
  );
  final mute = YapMenuAction(
    label: muted ? ChatActionStrings.unmute : ChatActionStrings.muteTitle,
    icon: muted ? Icons.notifications_none : Icons.notifications_off_outlined,
    onTap: () {
      if (muted) {
        unawaited(runChatAction(context, () => app.unmuteChat(c.id)));
      } else {
        unawaited(showMuteSheet(context, app, c));
      }
    },
  );
  final settings = YapMenuAction(
    label: ChatActionStrings.chatSettings,
    icon: Icons.tune,
    onTap: () => showChatSettingsSheet(context, app, c),
  );
  final delete = YapMenuAction(
    label: c.isGroup ? ChatActionStrings.leaveGroup : ChatActionStrings.deleteChat,
    icon: c.isGroup ? Icons.logout : Icons.delete_outline,
    destructive: true,
    onTap: () {
      unawaited(() async {
        await confirmAndDeleteChat(context, app, c);
        if (app.pendingDelete?.conversationId == c.id) onDeleted?.call();
      }());
    },
  );
  final blocked = !c.isGroup && app.isBlocked(c.peer);
  final YapMenuAction? block = c.isGroup
      ? null
      : blocked
      ? YapMenuAction(
          label: ChatActionStrings.unblock,
          icon: Icons.lock_open_outlined,
          onTap: () {
            unawaited(unblockFromChat(context, app, c));
          },
        )
      : YapMenuAction(
          label: ChatActionStrings.blockAction,
          icon: Icons.block,
          destructive: true,
          onTap: () {
            unawaited(() async {
              await confirmAndBlock(context, app, c);
              if (app.pendingDelete?.conversationId == c.id) onDeleted?.call();
            }());
          },
        );
  final YapMenuAction? report = c.isGroup
      ? null
      : YapMenuAction(
          label: ModerationStrings.reportAction,
          icon: Icons.flag_outlined,
          onTap: () {
            if (!context.mounted) return;
            unawaited(showReportSheet(context, app, targetUsername: c.peer, conversationId: c.id));
          },
        );
  // The swipe panel is narrow, so its delete says just "Delete" (or "Leave" for a group).
  final swipeDelete = YapMenuAction(
    label: c.isGroup ? HomeStrings.leaveShort : ChatActionStrings.deleteConfirmAction,
    icon: delete.icon,
    destructive: true,
    onTap: delete.onTap,
  );
  return (
    swipeStart: [pin, read],
    swipeEnd: [mute, swipeDelete],
    menu: [
      read,
      pin,
      const YapMenuDivider(),
      mute,
      settings,
      if (report != null || block != null) ...[
        const YapMenuDivider(),
        ?report,
        ?block,
      ],
      const YapMenuDivider(),
      delete,
    ],
  );
}

/// The actions on a message request: accept, decline and, for a person (not a group), report and block.
List<YapMenuEntry> requestMenu(BuildContext context, YapApp app, Conversation c) => [
  YapMenuAction(
    label: HomeStrings.acceptAction,
    icon: Icons.check,
    onTap: () => runRequestAction(context, () => app.accept(c)),
  ),
  YapMenuAction(
    label: HomeStrings.declineAction,
    icon: Icons.close,
    onTap: () => runRequestAction(context, () => app.decline(c)),
  ),
  if (!c.isGroup) ...[
    const YapMenuDivider(),
    YapMenuAction(
      label: ModerationStrings.reportAction,
      icon: Icons.flag_outlined,
      onTap: () {
        if (!context.mounted) return;
        unawaited(showReportSheet(context, app, targetUsername: c.peer, conversationId: c.id));
      },
    ),
    YapMenuAction(
      label: HomeStrings.blockAction,
      icon: Icons.block,
      destructive: true,
      onTap: () => confirmAndBlock(context, app, c),
    ),
  ],
];

/// Runs a row action and shows a plain SnackBar if the server refuses it or the request fails.
/// Returns whether it succeeded, so follow-up UI (toasts, callbacks) only runs on success.
Future<bool> runChatAction(
  BuildContext context,
  Future<void> Function() action, {
  ScaffoldMessengerState? messenger,
}) async {
  final captured = messenger ?? (context.mounted ? ScaffoldMessenger.maybeOf(context) : null);
  void report(String text) {
    final target = context.mounted ? (ScaffoldMessenger.maybeOf(context) ?? captured) : captured;
    if (target == null || !target.mounted) return;
    target
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  try {
    await action();
    return true;
  } on ApiException catch (e) {
    report(e.message.trim().isEmpty ? MenuStrings.actionFailed : e.message);
    return false;
  } catch (_) {
    report(MenuStrings.actionFailed);
    return false;
  }
}

/// Runs a request action; a server refusal is shown as a SnackBar.
Future<void> runRequestAction(BuildContext context, Future<void> Function() action) async {
  await runChatAction(context, action);
}

/// The duration choice for a mute. The chosen duration is written to the synced chat state.
Future<void> showMuteSheet(BuildContext context, YapApp app, Conversation c) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final choice = await YapSheet.show<MuteFor>(context, builder: (_) => _MuteChoices(name: c.title));
  if (choice == null || !context.mounted) return;
  await runChatAction(context, () => app.muteChat(c.id, muteDuration(choice)), messenger: messenger);
}

/// Asks, then deletes the chat for me (a group: leaves it too). A toast offers Undo for the undo window.
Future<void> confirmAndDeleteChat(BuildContext context, YapApp app, Conversation c) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ok = await YapSheet.show<bool>(
    context,
    builder: (_) => _Confirm(
      message: c.isGroup ? ChatActionStrings.groupDeleteConfirm : ChatActionStrings.deleteConfirm(c.title),
      action: c.isGroup ? ChatActionStrings.groupDeleteAction : ChatActionStrings.deleteConfirmAction,
      destructive: true,
    ),
  );
  if (ok != true || !context.mounted) return;
  final deleted = await runChatAction(context, () => app.deleteChat(c.id), messenger: messenger);
  final target = context.mounted ? (ScaffoldMessenger.maybeOf(context) ?? messenger) : messenger;
  if (deleted && app.pendingDelete?.conversationId == c.id) {
    _showDeleteToastWithMessenger(target, app, c.id);
  }
}

/// The "Chat deleted" toast with Undo. Undo takes back the chat only while it is still waiting.
void showDeleteToast(BuildContext context, YapApp app, String id) {
  _showDeleteToastWithMessenger(ScaffoldMessenger.maybeOf(context), app, id);
}

void _showDeleteToastWithMessenger(ScaffoldMessengerState? messenger, YapApp app, String id) {
  if (messenger == null || !messenger.mounted) return;
  messenger
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: const Text(ChatActionStrings.chatDeleted),
        duration: app.deleteUndoWindow,
        action: SnackBarAction(
          label: ChatActionStrings.undo,
          onPressed: () {
            if (app.pendingDelete?.conversationId == id) app.undoDeleteChat();
          },
        ),
      ),
    );
}

enum _BlockChoice { block, blockAndDelete }

/// Asks, then blocks the person of a direct chat. "Block" blocks only; "Block and delete" also
/// deletes the chat for me, with the usual Undo toast.
Future<void> confirmAndBlock(BuildContext context, YapApp app, Conversation c) =>
    confirmAndBlockPerson(context, app, c.peer, conversationId: c.id);

/// Asks, then blocks [peer]. With a [conversationId] (their direct chat) the sheet also offers
/// "Block and delete". After a plain block the toast offers Undo (unblock).
Future<void> confirmAndBlockPerson(BuildContext context, YapApp app, String peer, {String? conversationId}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final choice = await YapSheet.show<_BlockChoice>(
    context,
    builder: (_) => _BlockConfirm(message: ChatActionStrings.blockConfirm(peer), withDelete: conversationId != null),
  );
  if (choice == null || !context.mounted) return;
  if (choice == _BlockChoice.blockAndDelete && conversationId != null) {
    final done = await runChatAction(context, () => app.blockAndDeleteChat(conversationId), messenger: messenger);
    final target = context.mounted ? (ScaffoldMessenger.maybeOf(context) ?? messenger) : messenger;
    if (done && app.pendingDelete?.conversationId == conversationId) {
      _showDeleteToastWithMessenger(target, app, conversationId);
    }
    return;
  }
  final blocked = await runChatAction(context, () => app.blockUser(peer), messenger: messenger);
  final target = context.mounted ? (ScaffoldMessenger.maybeOf(context) ?? messenger) : messenger;
  if (!blocked || target == null || !target.mounted) return;
  target
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text(ChatActionStrings.blockedToast(peer)),
        action: SnackBarAction(
          label: ChatActionStrings.undo,
          onPressed: () {
            unawaited(_unblockWithMessenger(target, app, peer));
          },
        ),
      ),
    );
}

Future<void> _unblockWithMessenger(ScaffoldMessengerState messenger, YapApp app, String peer) async {
  try {
    await app.unblockUser(peer);
    if (!messenger.mounted) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(ChatActionStrings.unblockedToast(peer))));
  } on ApiException catch (e) {
    if (!messenger.mounted) return;
    final text = e.message.trim().isEmpty ? MenuStrings.actionFailed : e.message;
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text)));
  } catch (_) {
    if (!messenger.mounted) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(const SnackBar(content: Text(MenuStrings.actionFailed)));
  }
}

/// Unblocks the person of a direct chat, and says so.
Future<void> unblockFromChat(BuildContext context, YapApp app, Conversation c) => unblockPerson(context, app, c.peer);

/// Unblocks [peer] and says so.
Future<void> unblockPerson(BuildContext context, YapApp app, String peer) async {
  final messenger = context.mounted ? ScaffoldMessenger.maybeOf(context) : null;
  final done = await runChatAction(context, () => app.unblockUser(peer), messenger: messenger);
  final target = context.mounted ? (ScaffoldMessenger.maybeOf(context) ?? messenger) : messenger;
  if (!done || target == null || !target.mounted) return;
  target
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(ChatActionStrings.unblockedToast(peer))));
}

class _Confirm extends StatelessWidget {
  const _Confirm({required this.message, required this.action, this.destructive = false});
  final String message;
  final String action;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Padding(
      padding: const EdgeInsets.fromLTRB(YapSpace.xl, YapSpace.lg, YapSpace.xl, YapSpace.xl),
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
                      ? FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onDanger)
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

/// The block confirmation: Block, Block and delete, and Cancel.
class _BlockConfirm extends StatelessWidget {
  const _BlockConfirm({required this.message, this.withDelete = false});
  final String message;
  final bool withDelete;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Padding(
      padding: const EdgeInsets.fromLTRB(YapSpace.xl, YapSpace.lg, YapSpace.xl, YapSpace.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(message, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: YapSpace.xl),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onDanger),
            onPressed: () => Navigator.pop(context, _BlockChoice.block),
            child: const Text(ChatActionStrings.blockAction),
          ),
          const SizedBox(height: YapSpace.sm),
          if (withDelete) ...[
            OutlinedButton(
              style: OutlinedButton.styleFrom(foregroundColor: c.danger),
              onPressed: () => Navigator.pop(context, _BlockChoice.blockAndDelete),
              child: const Text(ChatActionStrings.blockAndDeleteAction),
            ),
            const SizedBox(height: YapSpace.sm),
          ],
          TextButton(onPressed: () => Navigator.pop(context), child: const Text(HomeStrings.cancel)),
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
            padding: const EdgeInsets.fromLTRB(YapSpace.xl, 0, YapSpace.xl, YapSpace.sm),
            child: Text('${ChatActionStrings.muteTitle} $name', style: Theme.of(context).textTheme.titleMedium),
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
      IconButton.filledTonal(
        tooltip: HomeStrings.acceptTooltip(c.title),
        style: IconButton.styleFrom(backgroundColor: colors.accentSoft, foregroundColor: colors.onAccentSoft),
        icon: const Icon(Icons.check),
        onPressed: () => runRequestAction(context, () => app.accept(c)),
      ),
    ],
  );
}
