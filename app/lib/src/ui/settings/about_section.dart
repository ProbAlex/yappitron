// About: the version, and what the server can and cannot see (see docs/THREAT_MODEL.md).

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import 'diagnostics_screen.dart';
import 'settings_widgets.dart';

/// Keep in step with `version:` in app/pubspec.yaml.
const yappVersion = '1.0.0';

class AboutSection extends StatelessWidget {
  const AboutSection({super.key, required this.app});
  final YapApp app;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = context.yap.textMuted;
    return SettingsList(children: [
      YapSettingsTile(title: SettingsStrings.versionLabel, subtitle: yappVersion, icon: Icons.info_outline),
      YapSettingsTile(
        title: SettingsStrings.diagnosticsTitle,
        subtitle: SettingsStrings.diagnosticsHelp,
        icon: Icons.bug_report_outlined,
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DiagnosticsScreen())),
      ),
      const YapSectionHeader(title: SettingsStrings.seesTitle),
      for (final line in SettingsStrings.seesList) _Bullet(line),
      const YapSectionHeader(title: SettingsStrings.cannotSeeTitle),
      for (final line in SettingsStrings.cannotSeeList) _Bullet(line),
      Padding(
        padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.lg, YapSpace.lg, 0),
        child: Text(SettingsStrings.aboutFooter, style: theme.textTheme.bodySmall?.copyWith(color: muted)),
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
      padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.xs, YapSpace.lg, YapSpace.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text('•', style: TextStyle(color: context.yap.textMuted)),
          ),
          const SizedBox(width: YapSpace.sm),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}
