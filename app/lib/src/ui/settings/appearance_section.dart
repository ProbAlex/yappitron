// Appearance (theme, text size, motion) and Calls (what a call starts with).

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/settings.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import 'settings_widgets.dart';

class AppearanceSection extends StatelessWidget {
  const AppearanceSection({super.key, required this.app});
  final YapApp app;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final s = app.settings;
        return SettingsList(children: [
          const YapSectionHeader(title: SettingsStrings.themeTitle),
          ChoiceTile<ThemePreference>(
            title: SettingsStrings.themeTitle,
            subtitle: SettingsStrings.themeHelp,
            value: s.theme,
            options: const [
              ChoiceOption(ThemePreference.system, SettingsStrings.themeSystem),
              ChoiceOption(ThemePreference.light, SettingsStrings.themeLight),
              ChoiceOption(ThemePreference.dark, SettingsStrings.themeDark),
            ],
            onChanged: (v) => app.updateSettings((x) => x.theme = v),
          ),
          const YapSectionHeader(title: SettingsStrings.textSizeTitle),
          _TextSizeSlider(
            value: s.textScale,
            onCommit: (v) => app.updateSettings((x) => x.textScale = v),
          ),
          YapSwitchTile(
            title: SettingsStrings.reduceMotionTitle,
            subtitle: SettingsStrings.reduceMotionHelp,
            value: s.reduceMotion,
            onChanged: (v) => app.updateSettings((x) => x.reduceMotion = v),
          ),
        ]);
      },
    );
  }
}

/// A slider from 80% to 160%. It previews while it moves and saves when released, so the synced
/// copy is written once per drag rather than once per step.
class _TextSizeSlider extends StatefulWidget {
  const _TextSizeSlider({required this.value, required this.onCommit});
  final double value;
  final ValueChanged<double> onCommit;

  @override
  State<_TextSizeSlider> createState() => _TextSizeSliderState();
}

class _TextSizeSliderState extends State<_TextSizeSlider> {
  late double _preview = widget.value;
  bool _dragging = false;

  @override
  void didUpdateWidget(covariant _TextSizeSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging) _preview = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    final percent = (_preview * 100).round();
    final media = MediaQuery.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: YapSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Slider(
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
              ),
              SizedBox(width: 56, child: Text('$percent%', textAlign: TextAlign.end)),
            ],
          ),
          const SizedBox(height: YapSpace.sm),
          MediaQuery(
            data: media.copyWith(textScaler: TextScaler.linear(_preview)),
            child: Text(SettingsStrings.textSizeSample, style: Theme.of(context).textTheme.bodyLarge),
          ),
          const SizedBox(height: YapSpace.sm),
          Text(SettingsStrings.textSizeHelp, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

class CallsSection extends StatelessWidget {
  const CallsSection({super.key, required this.app});
  final YapApp app;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final s = app.settings;
        return SettingsList(children: [
          const YapSectionHeader(title: SettingsStrings.calls),
          YapSwitchTile(
            title: SettingsStrings.callCamTitle,
            subtitle: SettingsStrings.callsHelp,
            value: s.callsStartWithCamera,
            onChanged: (v) => app.updateSettings((x) => x.callsStartWithCamera = v),
          ),
          YapSwitchTile(
            title: SettingsStrings.callMicTitle,
            subtitle: SettingsStrings.callsHelp,
            value: s.callsStartWithMic,
            onChanged: (v) => app.updateSettings((x) => x.callsStartWithMic = v),
          ),
        ]);
      },
    );
  }
}
