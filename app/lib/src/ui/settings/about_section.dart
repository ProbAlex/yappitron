// About: the version, and what the server can and cannot see (see docs/THREAT_MODEL.md).

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import 'diagnostics_screen.dart';
import 'settings_group.dart';
import 'settings_widgets.dart';

/// Keep in step with `version:` in app/pubspec.yaml.
const yappVersion = '1.0.0';

class AboutSection extends StatelessWidget {
  const AboutSection({super.key, required this.app, this.largeTitle});
  final YapApp app;
  final String? largeTitle;

  @override
  Widget build(BuildContext context) {
    return SettingsList(largeTitle: largeTitle, children: [
      SettingsGroup(
        footer: SettingsStrings.aboutFooter,
        children: [
          SettingsRow(
            title: SettingsStrings.versionLabel,
            subtitle: yappVersion,
            icon: Icons.info_outline,
            tone: SettingsTone.muted,
          ),
          SettingsRow(
            title: SettingsStrings.diagnosticsTitle,
            subtitle: SettingsStrings.diagnosticsHelp,
            icon: Icons.bug_report_outlined,
            tone: SettingsTone.muted,
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DiagnosticsScreen())),
          ),
        ],
      ),
      SettingsGroup(
        header: SettingsStrings.seesTitle,
        children: [for (final line in SettingsStrings.seesList) _Bullet(line)],
      ),
      SettingsGroup(
        header: SettingsStrings.cannotSeeTitle,
        children: [for (final line in SettingsStrings.cannotSeeList) _Bullet(line)],
      ),
    ]);
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.md, YapSpace.lg, YapSpace.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text('•', style: TextStyle(color: context.yap.textMuted)),
          ),
          const SizedBox(width: YapSpace.sm),
          Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyLarge)),
        ],
      ),
    );
  }
}
