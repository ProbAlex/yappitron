// Per-chat settings, opened from a chat's menu. Overrides stay on this device. Each one only
// changes what I send, except mute and clearing, which only touch this device.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../../state/settings.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import 'chats_media_section.dart' show timerChoices;
import 'settings_widgets.dart';

/// Open the chat settings for [conversation] as a bottom sheet.
Future<void> showChatSettingsSheet(BuildContext context, YapApp app, Conversation conversation) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => ChatSettingsSheet(app: app, conversation: conversation),
  );
}

class ChatSettingsSheet extends StatefulWidget {
  const ChatSettingsSheet({super.key, required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  @override
  State<ChatSettingsSheet> createState() => _ChatSettingsSheetState();
}

class _ChatSettingsSheetState extends State<ChatSettingsSheet> {
  late Listenable _listenable = _merge(widget.app, widget.conversation.id);

  static Listenable _merge(YapApp app, String convId) => Listenable.merge([
    app.messagesChanges(convId),
    app.chatListChanges,
    app.rootChanges,
  ]);

  YapApp get app => widget.app;
  Conversation get conversation => widget.conversation;

  @override
  void didUpdateWidget(ChatSettingsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app || oldWidget.conversation.id != widget.conversation.id) {
      _listenable = _merge(widget.app, widget.conversation.id);
    }
  }

  Future<void> _clear(BuildContext context) async {
    final ok = await confirmDialog(
      context,
      title: SettingsStrings.chatClearConfirmTitle,
      body: SettingsStrings.chatClearConfirmBody,
      action: SettingsStrings.clearAction,
      destructive: true,
    );
    if (!ok) return;
    await app.clearLocalHistory(conversation);
    if (context.mounted) settingsSnack(context, SettingsStrings.chatCleared);
  }

  Future<void> _setTimer(BuildContext context, Conversation c, int seconds) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await app.setChatTimer(c, seconds);
    } on ApiException catch (e) {
      final target = context.mounted ? (ScaffoldMessenger.maybeOf(context) ?? messenger) : messenger;
      if (target != null && target.mounted) {
        final msg = e.message.trim().isEmpty ? SettingsStrings.saveFailed : e.message;
        target.showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (_) {
      final target = context.mounted ? (ScaffoldMessenger.maybeOf(context) ?? messenger) : messenger;
      if (target != null && target.mounted) {
        target.showSnackBar(const SnackBar(content: Text(SettingsStrings.saveFailed)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final c = app.conversation(conversation.id) ?? conversation;
        final chat = c.chat;
        final defaults = app.settings;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: YapLayout.maxContentWidth, maxHeight: MediaQuery.sizeOf(context).height * 0.9),
            child: SingleChildScrollView(
              padding: EdgeInsets.only(bottom: bottom + YapSpace.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.sm, YapSpace.lg, YapSpace.sm),
                    child: Text(SettingsStrings.chatSheetTitle, style: theme.textTheme.titleLarge),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(YapSpace.lg, 0, YapSpace.lg, YapSpace.sm),
                    child: Text(SettingsStrings.chatSheetHelp, style: theme.textTheme.bodySmall),
                  ),
                  ChoiceTile<TypingMode?>(
                    title: SettingsStrings.chatTypingTitle,
                    subtitle: SettingsStrings.typingHelp,
                    value: chat.typingMode,
                    options: [
                      const ChoiceOption(null, SettingsStrings.useDefault),
                      const ChoiceOption(TypingMode.preview, SettingsStrings.typingPreview, SettingsStrings.typingPreviewHelp),
                      const ChoiceOption(TypingMode.indicator, SettingsStrings.typingIndicator, SettingsStrings.typingIndicatorHelp),
                      const ChoiceOption(TypingMode.off, SettingsStrings.typingOff, SettingsStrings.typingOffHelp),
                    ],
                    onChanged: (v) => app.setTypingMode(c, v),
                  ),
                  ChoiceTile<bool?>(
                    title: SettingsStrings.chatDeliveredTitle,
                    subtitle: SettingsStrings.deliveredHelp,
                    value: chat.sendDelivered,
                    options: [
                      ChoiceOption(null, SettingsStrings.useDefault, defaults.sendDelivered ? SettingsStrings.on : SettingsStrings.off),
                      const ChoiceOption(true, SettingsStrings.on),
                      const ChoiceOption(false, SettingsStrings.off),
                    ],
                    onChanged: (v) => app.setChatReceipts(c, delivered: v, read: chat.sendRead),
                  ),
                  ChoiceTile<bool?>(
                    title: SettingsStrings.chatReadTitle,
                    subtitle: SettingsStrings.readHelp,
                    value: chat.sendRead,
                    options: [
                      ChoiceOption(null, SettingsStrings.useDefault, defaults.sendRead ? SettingsStrings.on : SettingsStrings.off),
                      const ChoiceOption(true, SettingsStrings.on),
                      const ChoiceOption(false, SettingsStrings.off),
                    ],
                    onChanged: (v) => app.setChatReceipts(c, delivered: chat.sendDelivered, read: v),
                  ),
                  ChoiceTile<int>(
                    title: SettingsStrings.chatTimerTitle,
                    subtitle: SettingsStrings.chatTimerHelp,
                    value: app.timerSecondsFor(c),
                    options: timerChoices,
                    onChanged: (v) => _setTimer(context, c, v),
                  ),
                  YapSwitchTile(
                    title: SettingsStrings.chatMuteTitle,
                    subtitle: SettingsStrings.chatMuteHelp,
                    value: app.isMuted(c.id),
                    onChanged: (v) => v ? app.muteChat(c.id, null) : app.unmuteChat(c.id),
                  ),
                  YapSettingsTile(
                    title: SettingsStrings.chatClearTitle,
                    subtitle: SettingsStrings.chatClearHelp,
                    icon: Icons.delete_sweep_outlined,
                    onTap: () => _clear(context),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.md, YapSpace.lg, 0),
                    child: Text(SettingsStrings.onlyThisDevice, style: theme.textTheme.bodySmall?.copyWith(color: context.yap.textMuted)),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
