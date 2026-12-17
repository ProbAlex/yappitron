// Per-chat settings, opened from a chat's menu. Overrides stay on this device. Each one only
// changes what I send, except mute and clearing, which only touch this device.

import 'package:material_ui/material_ui.dart';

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
    builder: (_) => ChatSettingsSheet(app: app, conversation: conversation),
  );
}

class ChatSettingsSheet extends StatelessWidget {
  const ChatSettingsSheet({super.key, required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottom = MediaQuery.viewInsetsOf(context).bottom + MediaQuery.paddingOf(context).bottom;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final c = app.conversation(conversation.id) ?? conversation;
        final chat = c.chat;
        final defaults = app.settings;
        return SafeArea(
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
                    onChanged: (v) => app.updateChatSettings(c, (x) => x.typingMode = v),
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
                    onChanged: (v) => app.updateChatSettings(c, (x) => x.sendDelivered = v),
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
                    onChanged: (v) => app.updateChatSettings(c, (x) => x.sendRead = v),
                  ),
                  ChoiceTile<int?>(
                    title: SettingsStrings.chatTimerTitle,
                    subtitle: SettingsStrings.chatTimerHelp,
                    value: chat.disappearAfterSeconds,
                    options: [
                      const ChoiceOption(null, SettingsStrings.useDefault),
                      for (final o in timerChoices) ChoiceOption<int?>(o.value, o.label),
                    ],
                    onChanged: (v) => app.updateChatSettings(c, (x) => x.disappearAfterSeconds = v),
                  ),
                  YapSwitchTile(
                    title: SettingsStrings.chatMuteTitle,
                    subtitle: SettingsStrings.chatMuteHelp,
                    value: chat.muted,
                    onChanged: (v) => app.updateChatSettings(c, (x) => x.muted = v),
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
