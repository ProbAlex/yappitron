// Chats (defaults, sending, history and export) and Media (automatic downloads, photo details).

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../strings/settings.dart';
import '../theme/widgets.dart';
import 'settings_widgets.dart';

/// Choices for "New chats start with this timer" (seconds; 0 means messages stay).
const timerChoices = [
  ChoiceOption(0, SettingsStrings.timerOff),
  ChoiceOption(30, SettingsStrings.timer30s),
  ChoiceOption(300, SettingsStrings.timer5m),
  ChoiceOption(3600, SettingsStrings.timer1h),
  ChoiceOption(86400, SettingsStrings.timer1d),
  ChoiceOption(604800, SettingsStrings.timer1w),
];

class ChatsSection extends StatelessWidget {
  const ChatsSection({super.key, required this.app});
  final YapApp app;

  Future<void> _clearAll(BuildContext context) async {
    final ok = await confirmDialog(
      context,
      title: SettingsStrings.clearAllConfirmTitle,
      body: SettingsStrings.clearAllConfirmBody,
      action: SettingsStrings.clearAction,
      destructive: true,
    );
    if (!ok) return;
    await app.clearAllLocalHistory();
    if (context.mounted) settingsSnack(context, SettingsStrings.cleared);
  }

  Future<void> _export(BuildContext context) async {
    try {
      final json = await app.exportData();
      final stamp = DateTime.now().toIso8601String().substring(0, 10);
      final path = await FilePicker.saveFile(
        fileName: 'yappitron-export-$stamp.json',
        bytes: Uint8List.fromList(utf8.encode(json)),
        mimeType: 'application/json',
      );
      if (path != null && context.mounted) settingsSnack(context, SettingsStrings.exportSaved);
    } catch (_) {
      if (context.mounted) settingsSnack(context, SettingsStrings.exportFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final s = app.settings;
        return SettingsList(
          children: [
            ChoiceTile<int>(
              title: SettingsStrings.timerTitle,
              subtitle: SettingsStrings.timerHelp,
              value: s.disappearAfterSeconds,
              options: timerChoices,
              onChanged: (v) => app.updateSettings((x) => x.disappearAfterSeconds = v),
            ),
            const YapSectionHeader(title: SettingsStrings.chats),
            YapSwitchTile(
              title: SettingsStrings.enterSendsTitle,
              subtitle: SettingsStrings.enterSendsHelp,
              value: s.enterToSend,
              onChanged: (v) => app.updateSettings((x) => x.enterToSend = v),
            ),
            YapSwitchTile(
              title: SettingsStrings.markdownTitle,
              subtitle: SettingsStrings.markdownHelp,
              value: s.renderMarkdown,
              onChanged: (v) => app.updateSettings((x) => x.renderMarkdown = v),
            ),
            YapSwitchTile(
              title: SettingsStrings.confirmLinksTitle,
              subtitle: SettingsStrings.confirmLinksHelp,
              value: s.confirmLinks,
              onChanged: (v) => app.updateSettings((x) => x.confirmLinks = v),
            ),
            YapSettingsTile(
              title: SettingsStrings.clearAllTitle,
              subtitle: SettingsStrings.clearAllHelp,
              icon: Icons.delete_sweep_outlined,
              onTap: () => _clearAll(context),
            ),
            YapSettingsTile(
              title: SettingsStrings.exportTitle,
              subtitle: SettingsStrings.exportHelp,
              icon: Icons.download_outlined,
              onTap: () => _export(context),
            ),
          ],
        );
      },
    );
  }
}

/// Choices for "Download files automatically" (MB; 0 means never).
final fileSizeChoices = [
  ChoiceOption(0, SettingsStrings.dlFilesNever),
  ChoiceOption(1, SettingsStrings.dlFilesUpTo(1)),
  ChoiceOption(5, SettingsStrings.dlFilesUpTo(5)),
  ChoiceOption(10, SettingsStrings.dlFilesUpTo(10)),
  ChoiceOption(25, SettingsStrings.dlFilesUpTo(25)),
  ChoiceOption(100, SettingsStrings.dlFilesUpTo(100)),
];

/// The automatic download rules are device-local (not synced): they change this device only.
class MediaSection extends StatelessWidget {
  const MediaSection({super.key, required this.app});
  final YapApp app;

  @override
  Widget build(BuildContext context) {
    final d = app.device;
    return ListenableBuilder(
      listenable: Listenable.merge([app, d]),
      builder: (context, _) {
        final s = app.settings;
        return SettingsList(
          children: [
            YapSwitchTile(
              title: SettingsStrings.dlImagesTitle,
              subtitle: SettingsStrings.dlImagesHelp,
              value: d.autoDownloadImages,
              onChanged: (v) => d.setAutoDownloadImages(v),
            ),
            YapSwitchTile(
              title: SettingsStrings.dlVideosTitle,
              subtitle: SettingsStrings.dlVideosHelp,
              value: d.autoDownloadVideos,
              onChanged: (v) => d.setAutoDownloadVideos(v),
            ),
            ChoiceTile<int>(
              title: SettingsStrings.dlFilesTitle,
              subtitle: SettingsStrings.dlFilesHelp,
              value: d.autoDownloadFilesMaxMb,
              options: fileSizeChoices,
              onChanged: (v) => d.setAutoDownloadFilesMaxMb(v),
            ),
            YapSwitchTile(
              title: SettingsStrings.stripTitle,
              subtitle: SettingsStrings.stripHelp,
              value: s.stripPhotoMetadata,
              onChanged: (v) => app.updateSettings((x) => x.stripPhotoMetadata = v),
            ),
          ],
        );
      },
    );
  }
}
