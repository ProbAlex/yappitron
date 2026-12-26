import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../../state/links.dart';
import '../attachments.dart';
import '../media/image_copy.dart';
import '../moderation/report_sheet.dart';
import '../receipts/seen_by.dart';
import '../strings/chat.dart';
import '../strings/media.dart';
import '../strings/menu.dart';
import '../strings/moderation.dart';
import '../strings/pins.dart';
import '../widgets/action_menu.dart';
import 'chat_controller.dart';

List<YapMenuEntry> messageMenu(
  BuildContext context,
  YapApp app,
  Conversation conversation,
  ChatMessage message,
) {
  final actions = ChatActionsScope.maybeOf(context);
  final canSend = conversation.state == ConversationState.joined &&
      !conversation.stale &&
      (conversation.isGroup || !app.isBlocked(conversation.peer));
  final text = app.copyableText(message);
  final links = <String>{
    for (final part in splitLinks(message.text))
      if (part.url != null) part.url.toString(),
    for (final preview in message.previews) preview.url,
  };
  final photos = message.attachments.where((a) => a.kind == AttachmentKind.image).toList();

  void toast(String label, {ScaffoldMessengerState? fallback}) {
    final target = context.mounted ? (ScaffoldMessenger.maybeOf(context) ?? fallback) : fallback;
    if (target != null && target.mounted) {
      target.showSnackBar(SnackBar(content: Text(label)));
    }
  }

  Future<void> run(Future<void> Function() action) async {
    final messenger = context.mounted ? ScaffoldMessenger.maybeOf(context) : null;
    try {
      await action();
    } on MessageActionException catch (error) {
      toast(error.message, fallback: messenger);
    } on ApiException catch (error) {
      toast(error.message, fallback: messenger);
    } catch (_) {
      toast(MenuStrings.actionFailed, fallback: messenger);
    }
  }

  Future<void> copy(String value) => run(() async {
    final messenger = context.mounted ? ScaffoldMessenger.maybeOf(context) : null;
    await Clipboard.setData(ClipboardData(text: value));
    toast(ChatStrings.copied, fallback: messenger);
  });

  YapMenuAction linkAction(String link, bool single) => YapMenuAction(
    label: single ? MenuStrings.copyLink : link,
    icon: Icons.link,
    onTap: () {
      if (!context.mounted) return;
      copy(link);
    },
  );

  List<YapMenuEntry> photoActions(Attachment photo) => [
    if (imageCopySupported)
      YapMenuAction(
        label: MenuStrings.copyImage,
        icon: Icons.copy,
        onTap: () {
          if (!context.mounted) return;
          run(() async {
            final messenger = context.mounted ? ScaffoldMessenger.maybeOf(context) : null;
            final copied = await copyImage(await app.loadAttachment(photo), photo.mime);
            toast(copied ? MediaStrings.imageCopied : MenuStrings.actionFailed, fallback: messenger);
          });
        },
      ),
    YapMenuAction(
      label: MenuStrings.saveImage,
      icon: Icons.download_outlined,
      onTap: () {
        if (!context.mounted) return;
        saveAttachment(context, app, photo);
      },
    ),
  ];

  return [
    if (!message.retracted && canSend && actions != null) ...[
      YapMenuReactions(
        selected: message.reactions[app.username],
        onPick: (emoji) {
          if (!context.mounted) return;
          actions.react(message, emoji);
        },
      ),
      YapMenuAction(
        label: MenuStrings.reply,
        icon: Icons.reply,
        onTap: () {
          if (!context.mounted) return;
          actions.startReply(message);
        },
      ),
      if (message.ctl == null)
        YapMenuAction(
          label: message.pinned ? PinStrings.unpin : PinStrings.pin,
          icon: message.pinned ? Icons.push_pin : Icons.push_pin_outlined,
          onTap: () {
            if (!context.mounted) return;
            run(
              () => app.setMessagePinned(conversation.id, message.seq, !message.pinned),
            );
          },
        ),
    ],
    if (text != null) ...[
      YapMenuAction(
        label: MenuStrings.copyText,
        icon: Icons.copy,
        onTap: () {
          if (!context.mounted) return;
          copy(text);
        },
      ),
      YapMenuAction(
        label: MenuStrings.selectText,
        icon: Icons.text_fields,
        onTap: () {
          if (!context.mounted) return;
          showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text(MenuStrings.selectText),
              content: SingleChildScrollView(child: SelectableText(text)),
              actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text(MenuStrings.done))],
            ),
          );
        },
      ),
    ],
    if (links.length == 1) linkAction(links.single, true),
    if (links.length > 1)
      YapMenuSubmenu(label: MenuStrings.copyLink, icon: Icons.link, entries: [for (final link in links) linkAction(link, false)]),
    if (photos.length == 1) ...photoActions(photos.single),
    if (photos.length > 1)
      YapMenuSubmenu(
        label: MenuStrings.images,
        icon: Icons.photo_library_outlined,
        entries: [for (final photo in photos) YapMenuSubmenu(label: photo.name, icon: Icons.image_outlined, entries: photoActions(photo))],
      ),
    if (canSend && actions != null && message.attachments.isEmpty && text != null && app.canEdit(message))
      YapMenuAction(
        label: MenuStrings.edit,
        icon: Icons.edit_outlined,
        onTap: () {
          if (!context.mounted) return;
          actions.startEdit(message);
        },
      ),
    if (conversation.isGroup && message.mine && !message.retracted)
      YapMenuAction(
        label: MenuStrings.seenBy,
        icon: Icons.visibility_outlined,
        onTap: () {
          if (!context.mounted) return;
          showSeenBySheet(context, conversation, message);
        },
      ),
    const YapMenuDivider(),
    if (!message.mine)
      YapMenuAction(
        label: ModerationStrings.reportAction,
        icon: Icons.flag_outlined,
        onTap: () {
          if (!context.mounted) return;
          final target = message.sender.isNotEmpty
              ? message.sender
              : (conversation.isGroup ? null : conversation.peer);
          showReportSheet(
            context,
            app,
            targetUsername: target,
            conversationId: conversation.id,
            messageSeq: message.seq,
            messagePreview: message.text,
          );
        },
      ),
    YapMenuAction(
      label: MenuStrings.deleteForMe,
      icon: Icons.delete_outline,
      destructive: true,
      onTap: () {
        if (!context.mounted) return;
        run(() => app.deleteMessageForMe(conversation.id, message.seq));
      },
    ),
    if (canSend && app.canRetract(message))
      YapMenuAction(
        label: MenuStrings.deleteForEveryone,
        icon: Icons.delete_forever_outlined,
        destructive: true,
        onTap: () {
          if (!context.mounted) return;
          run(() async {
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: const Text(MenuStrings.deleteForEveryone),
                content: const Text(MenuStrings.deleteForEveryoneHelp),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text(ChatStrings.cancel)),
                  TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text(MenuStrings.deleteForEveryone)),
                ],
              ),
            );
            if (confirmed == true) await app.retractMessage(conversation.id, message.seq);
          });
        },
      ),
  ];
}
