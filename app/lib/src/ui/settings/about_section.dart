// About: the version, legal & support links, and what the server can and cannot see
// (see docs/THREAT_MODEL.md).

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../state/app_state.dart';
import '../legal_links.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import 'diagnostics_screen.dart';
import 'settings_group.dart';
import 'settings_widgets.dart';

/// Fallback when platform package metadata is unavailable (e.g. unit tests).
const yappVersion = '1.0.0';

class AboutSection extends StatefulWidget {
  const AboutSection({super.key, required this.app, this.largeTitle});
  final YapApp app;
  final String? largeTitle;

  @override
  State<AboutSection> createState() => _AboutSectionState();
}

class _AboutSectionState extends State<AboutSection> {
  String _version = yappVersion;

  @override
  void initState() {
    super.initState();
    unawaited(_loadVersion());
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final version = info.version.trim();
      final build = info.buildNumber.trim();
      if (version.isEmpty || !mounted) return;
      setState(() {
        _version = build.isNotEmpty ? '$version ($build)' : version;
      });
    } catch (_) {
      // MissingPluginException or unsupported host in tests: keep fallback yappVersion.
    }
  }

  @override
  Widget build(BuildContext context) {
    final serverUrl = widget.app.serverUrl;
    return SettingsList(largeTitle: widget.largeTitle, children: [
      SettingsGroup(
        footer: SettingsStrings.aboutFooter,
        children: [
          SettingsRow(
            title: SettingsStrings.versionLabel,
            subtitle: _version,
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
        header: 'Legal & Support',
        children: [
          SettingsRow(
            title: 'Privacy Policy',
            icon: Icons.privacy_tip_outlined,
            tone: SettingsTone.muted,
            onTap: () => unawaited(openLegalPage(context, serverUrl, '/privacy')),
          ),
          SettingsRow(
            title: 'Terms of Use',
            icon: Icons.description_outlined,
            tone: SettingsTone.muted,
            onTap: () => unawaited(openLegalPage(context, serverUrl, '/terms')),
          ),
          SettingsRow(
            title: 'Child Safety Standards',
            icon: Icons.verified_user_outlined,
            tone: SettingsTone.muted,
            onTap: () => unawaited(openLegalPage(context, serverUrl, '/child-safety')),
          ),
          SettingsRow(
            title: 'Support & Contact',
            subtitle: yappSupportEmail,
            icon: Icons.support_agent_outlined,
            tone: SettingsTone.muted,
            onTap: () => unawaited(openLegalPage(context, serverUrl, '/support')),
          ),
          SettingsRow(
            title: 'Open Source Licenses',
            icon: Icons.gavel_outlined,
            tone: SettingsTone.muted,
            onTap: () => showLicensePage(
              context: context,
              applicationName: 'Yappitron',
              applicationVersion: _version,
              applicationLegalese: 'Copyright (C) $yappDeveloperName — AGPL-3.0-or-later',
            ),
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
