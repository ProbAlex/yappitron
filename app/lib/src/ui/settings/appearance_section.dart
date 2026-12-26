// Appearance: the accent palette (with a live chat preview), theme, text size, and the motion and
// feedback switches. Calls (what a call starts with) is at the bottom of this file.

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/settings.dart';
import '../strings/settings.dart';
import '../theme/haptics.dart';
import '../theme/theme.dart';
import 'accent_picker.dart';
import 'settings_group.dart';
import 'settings_widgets.dart';

class AppearanceSection extends StatefulWidget {
  const AppearanceSection({super.key, required this.app, this.largeTitle});
  final YapApp app;
  final String? largeTitle;

  @override
  State<AppearanceSection> createState() => _AppearanceSectionState();
}

class _AppearanceSectionState extends State<AppearanceSection> {
  late Listenable _listenable = _merge(widget.app);

  static Listenable _merge(YapApp app) =>
      Listenable.merge([app.rootChanges, app.chatListChanges]);

  @override
  void didUpdateWidget(AppearanceSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) _listenable = _merge(widget.app);
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final s = app.settings;
        return SettingsList(largeTitle: widget.largeTitle, children: [
          SettingsGroup(
            header: SettingsStrings.accentTitle,
            footer: SettingsStrings.accentHelp,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.md, YapSpace.lg, YapSpace.md),
                child: AccentPicker(
                  selected: paletteFor(s.accent).id,
                  onChanged: (id) => app.updateSettings((x) => x.accent = id),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(YapSpace.lg, 0, YapSpace.lg, YapSpace.lg),
                child: ChatPreview(paletteId: paletteFor(s.accent).id),
              ),
            ],
          ),
          SettingsGroup(
            header: SettingsStrings.lookHeader,
            children: [
              ChoiceTile<ThemePreference>(
                title: SettingsStrings.themeTitle,
                subtitle: SettingsStrings.themeHelp,
                icon: Icons.brightness_6_outlined,
                value: s.theme,
                options: const [
                  ChoiceOption(ThemePreference.system, SettingsStrings.themeSystem),
                  ChoiceOption(ThemePreference.light, SettingsStrings.themeLight),
                  ChoiceOption(ThemePreference.dark, SettingsStrings.themeDark),
                ],
                onChanged: (v) => app.updateSettings((x) => x.theme = v),
              ),
              _TextSizeRow(
                value: s.textScale,
                onCommit: (v) => app.updateSettings((x) => x.textScale = v),
              ),
            ],
          ),
          SettingsGroup(
            header: SettingsStrings.motionHeader,
            children: [
              SettingsSwitchRow(
                title: SettingsStrings.reduceMotionTitle,
                subtitle: SettingsStrings.reduceMotionHelp,
                icon: Icons.animation_outlined,
                value: s.reduceMotion,
                onChanged: (v) => app.updateSettings((x) => x.reduceMotion = v),
              ),
              SettingsSwitchRow(
                title: SettingsStrings.hapticsTitle,
                subtitle: SettingsStrings.hapticsHelp,
                icon: Icons.vibration,
                value: s.haptics,
                onChanged: (v) {
                  Haptics.enabled = v;
                  app.updateSettings((x) => x.haptics = v);
                },
              ),
              SettingsSwitchRow(
                title: SettingsStrings.soundsTitle,
                subtitle: SettingsStrings.soundsHelp,
                icon: Icons.volume_up_outlined,
                value: s.sounds,
                onChanged: (v) => app.updateSettings((x) => x.sounds = v),
              ),
            ],
          ),
        ]);
      },
    );
  }
}

/// A slider from 80% to 160%. It previews while it moves and saves when released, so the synced
/// copy is written once per drag rather than once per step.
class _TextSizeRow extends StatefulWidget {
  const _TextSizeRow({required this.value, required this.onCommit});
  final double value;
  final ValueChanged<double> onCommit;

  @override
  State<_TextSizeRow> createState() => _TextSizeRowState();
}

class _TextSizeRowState extends State<_TextSizeRow> {
  late double _preview = widget.value;
  bool _dragging = false;

  @override
  void didUpdateWidget(covariant _TextSizeRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging) _preview = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    final percent = (_preview * 100).round();
    final media = MediaQuery.of(context);
    final c = context.yap;
    return Padding(
      padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.md, YapSpace.lg, YapSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SettingsIcon(icon: Icons.text_fields, tone: SettingsTone.accent),
              const SizedBox(width: YapSpace.md),
              Expanded(
                child: Text(SettingsStrings.textSizeTitle, style: Theme.of(context).textTheme.bodyLarge),
              ),
              Text('$percent%', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: c.textMuted)),
            ],
          ),
          Slider(
            min: 0.8,
            max: 1.6,
            divisions: 16,
            value: _preview.clamp(0.8, 1.6),
            label: '$percent%',
            onChanged: (v) => setState(() {
              _dragging = true;
              _preview = v;
            }),
            onChangeEnd: (v) {
              _dragging = false;
              widget.onCommit((v * 100).round() / 100);
            },
          ),
          MediaQuery(
            data: media.copyWith(textScaler: TextScaler.linear(_preview)),
            child: Text(SettingsStrings.textSizeSample, style: Theme.of(context).textTheme.bodyLarge),
          ),
          const SizedBox(height: YapSpace.xs),
          Text(SettingsStrings.textSizeHelp, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.textMuted)),
        ],
      ),
    );
  }
}

class CallsSection extends StatefulWidget {
  const CallsSection({super.key, required this.app, this.largeTitle});
  final YapApp app;
  final String? largeTitle;

  @override
  State<CallsSection> createState() => _CallsSectionState();
}

class _CallsSectionState extends State<CallsSection> {
  late Listenable _listenable = _merge(widget.app);

  static Listenable _merge(YapApp app) =>
      Listenable.merge([app.rootChanges, app.chatListChanges]);

  @override
  void didUpdateWidget(CallsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) _listenable = _merge(widget.app);
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final s = app.settings;
        return SettingsList(largeTitle: widget.largeTitle, children: [
          SettingsGroup(
            footer: SettingsStrings.callsHelp,
            children: [
              SettingsSwitchRow(
                title: SettingsStrings.callCamTitle,
                icon: Icons.videocam_outlined,
                tone: SettingsTone.success,
                value: s.callsStartWithCamera,
                onChanged: (v) => app.updateSettings((x) => x.callsStartWithCamera = v),
              ),
              SettingsSwitchRow(
                title: SettingsStrings.callMicTitle,
                icon: Icons.mic_none,
                tone: SettingsTone.success,
                value: s.callsStartWithMic,
                onChanged: (v) => app.updateSettings((x) => x.callsStartWithMic = v),
              ),
            ],
          ),
        ]);
      },
    );
  }
}
