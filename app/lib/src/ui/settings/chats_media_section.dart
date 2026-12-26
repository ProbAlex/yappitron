// Chats (defaults, sending, history and export, clearing history) and Media (automatic downloads,
// photo quality and metadata).

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/settings.dart';
import '../strings/settings.dart';
import '../strings/timer.dart';
import 'settings_group.dart';
import 'settings_widgets.dart';

/// Choices for a disappearing-message timer (seconds; 0 means messages stay). Used by the default
/// for new chats and by each chat's settings.
final timerChoices = [
  for (final s in const [0, 3600, 86400, 604800, 2419200]) ChoiceOption(s, TimerStrings.label(s)),
];

class ChatsSection extends StatefulWidget {
  const ChatsSection({super.key, required this.app, this.largeTitle});
  final YapApp app;
  final String? largeTitle;

  @override
  State<ChatsSection> createState() => _ChatsSectionState();
}

class _ChatsSectionState extends State<ChatsSection> {
  late Listenable _listenable = _merge(widget.app);

  static Listenable _merge(YapApp app) =>
      Listenable.merge([app.rootChanges, app.chatListChanges]);

  YapApp get app => widget.app;

  @override
  void didUpdateWidget(ChatsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) _listenable = _merge(widget.app);
  }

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
      listenable: _listenable,
      builder: (context, _) {
        final s = app.settings;
        return SettingsList(
          largeTitle: widget.largeTitle,
          children: [
            SettingsGroup(
              header: SettingsStrings.defaultsHeader,
              footer: SettingsStrings.timerHelp,
              children: [
                ChoiceTile<int>(
                  title: SettingsStrings.timerTitle,
                  icon: Icons.timer_outlined,
                  value: s.disappearAfterSeconds,
                  options: timerChoices,
                  onChanged: (v) => app.updateSettings((x) => x.disappearAfterSeconds = v),
                ),
              ],
            ),
            SettingsGroup(
              header: SettingsStrings.sendingHeader,
              children: [
                SettingsSwitchRow(
                  title: SettingsStrings.enterSendsTitle,
                  subtitle: SettingsStrings.enterSendsHelp,
                  icon: Icons.keyboard_return,
                  value: s.enterToSend,
                  onChanged: (v) => app.updateSettings((x) => x.enterToSend = v),
                ),
                SettingsSwitchRow(
                  title: SettingsStrings.markdownTitle,
                  subtitle: SettingsStrings.markdownHelp,
                  icon: Icons.text_snippet_outlined,
                  value: s.renderMarkdown,
                  onChanged: (v) => app.updateSettings((x) => x.renderMarkdown = v),
                ),
                SettingsSwitchRow(
                  title: SettingsStrings.confirmLinksTitle,
                  subtitle: SettingsStrings.confirmLinksHelp,
                  icon: Icons.link,
                  value: s.confirmLinks,
                  onChanged: (v) => app.updateSettings((x) => x.confirmLinks = v),
                ),
              ],
            ),
            SettingsGroup(
              header: SettingsStrings.historyHeader,
              children: [
                SettingsRow(
                  title: SettingsStrings.exportTitle,
                  subtitle: SettingsStrings.exportHelp,
                  icon: Icons.download_outlined,
                  onTap: () => _export(context),
                ),
              ],
            ),
            SettingsGroup(
              destructive: true,
              footer: SettingsStrings.clearAllHelp,
              children: [
                SettingsRow(
                  title: SettingsStrings.clearAllTitle,
                  icon: Icons.delete_sweep_outlined,
                  destructive: true,
                  onTap: () => _clearAll(context),
                ),
              ],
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

/// Choices for photo quality. Standard is the default.
final photoQualityChoices = [
  ChoiceOption(PhotoQuality.standard, SettingsStrings.photoStandard, SettingsStrings.photoStandardHelp),
  ChoiceOption(PhotoQuality.original, SettingsStrings.photoOriginal, SettingsStrings.photoOriginalHelp),
];

/// The automatic download rules are device-local (not synced): they change this device only.
class MediaSection extends StatefulWidget {
  const MediaSection({super.key, required this.app, this.largeTitle});
  final YapApp app;
  final String? largeTitle;

  @override
  State<MediaSection> createState() => _MediaSectionState();
}

class _MediaSectionState extends State<MediaSection> {
  late Listenable _listenable = _merge(widget.app);

  static Listenable _merge(YapApp app) =>
      Listenable.merge([app.rootChanges, app.chatListChanges, app.device]);

  @override
  void didUpdateWidget(MediaSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) _listenable = _merge(widget.app);
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final d = app.device;
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final s = app.settings;
        return SettingsList(
          largeTitle: widget.largeTitle,
          children: [
            SettingsGroup(
              header: SettingsStrings.downloadsHeader,
              children: [
                SettingsSwitchRow(
                  title: SettingsStrings.dlImagesTitle,
                  subtitle: SettingsStrings.dlImagesHelp,
                  icon: Icons.image_outlined,
                  value: d.autoDownloadImages,
                  onChanged: (v) => d.setAutoDownloadImages(v),
                ),
                SettingsSwitchRow(
                  title: SettingsStrings.dlVideosTitle,
                  subtitle: SettingsStrings.dlVideosHelp,
                  icon: Icons.movie_outlined,
                  value: d.autoDownloadVideos,
                  onChanged: (v) => d.setAutoDownloadVideos(v),
                ),
                SettingsSwitchRow(
                  title: SettingsStrings.dlVoiceTitle,
                  subtitle: SettingsStrings.dlVoiceHelp,
                  icon: Icons.mic_none,
                  value: d.autoDownloadVoice,
                  onChanged: d.setAutoDownloadVoice,
                ),
                ChoiceTile<int>(
                  title: SettingsStrings.dlFilesTitle,
                  subtitle: SettingsStrings.dlFilesHelp,
                  icon: Icons.attach_file,
                  value: d.autoDownloadFilesMaxMb,
                  options: fileSizeChoices,
                  onChanged: (v) => d.setAutoDownloadFilesMaxMb(v),
                ),
              ],
            ),
            SettingsGroup(
              header: SettingsStrings.photosHeader,
              footer: SettingsStrings.stripHelp,
              children: [
                ChoiceTile<PhotoQuality>(
                  title: SettingsStrings.photoQualityTitle,
                  subtitle: SettingsStrings.photoQualityHelp,
                  icon: Icons.photo_size_select_large_outlined,
                  value: s.photoQuality,
                  options: photoQualityChoices,
                  onChanged: (v) => app.updateSettings((x) => x.photoQuality = v),
                ),
                SettingsSwitchRow(
                  title: SettingsStrings.stripTitle,
                  icon: Icons.location_off_outlined,
                  value: s.stripPhotoMetadata,
                  onChanged: (v) => app.updateSettings((x) => x.stripPhotoMetadata = v),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
