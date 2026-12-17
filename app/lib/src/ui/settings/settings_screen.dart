// The settings screen. On a phone it is a list of sections, each opening its own page. On a
// tablet or desktop it is two panes: the sections on the left, the chosen one on the right.

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../strings/notifications.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import 'about_section.dart';
import 'account_section.dart';
import 'appearance_section.dart';
import 'chats_media_section.dart';
import 'notifications_section.dart';
import 'privacy_section.dart';
import 'security_section.dart';

enum SettingsSection { privacy, chats, media, appearance, security, calls, notifications, account, about }

/// The sections this device offers: Notifications only where pushes can work here.
List<SettingsSection> sectionsFor(YapApp app) => [
  for (final s in SettingsSection.values)
    if (s != SettingsSection.notifications || app.pushSupportedHere) s,
];

extension _SectionInfo on SettingsSection {
  String get title => switch (this) {
        SettingsSection.privacy => SettingsStrings.privacy,
        SettingsSection.chats => SettingsStrings.chats,
        SettingsSection.media => SettingsStrings.media,
        SettingsSection.appearance => SettingsStrings.appearance,
        SettingsSection.security => SettingsStrings.security,
        SettingsSection.calls => SettingsStrings.calls,
        SettingsSection.notifications => NotificationsStrings.navTitle,
        SettingsSection.account => SettingsStrings.account,
        SettingsSection.about => SettingsStrings.about,
      };

  String get navHelp => switch (this) {
        SettingsSection.privacy => SettingsStrings.privacyNav,
        SettingsSection.chats => SettingsStrings.chatsNav,
        SettingsSection.media => SettingsStrings.mediaNav,
        SettingsSection.appearance => SettingsStrings.appearanceNav,
        SettingsSection.security => SettingsStrings.securityNav,
        SettingsSection.calls => SettingsStrings.callsNav,
        SettingsSection.notifications => NotificationsStrings.navHelp,
        SettingsSection.account => SettingsStrings.accountNav,
        SettingsSection.about => SettingsStrings.aboutNav,
      };

  IconData get icon => switch (this) {
        SettingsSection.privacy => Icons.shield_outlined,
        SettingsSection.chats => Icons.chat_bubble_outline,
        SettingsSection.media => Icons.perm_media_outlined,
        SettingsSection.appearance => Icons.palette_outlined,
        SettingsSection.security => Icons.lock_outline,
        SettingsSection.calls => Icons.call_outlined,
        SettingsSection.notifications => Icons.notifications_outlined,
        SettingsSection.account => Icons.person_outline,
        SettingsSection.about => Icons.info_outline,
      };
}

/// The body for one section. Each one listens to [app] itself.
Widget sectionBody(YapApp app, SettingsSection section) => switch (section) {
      SettingsSection.privacy => PrivacySection(app: app),
      SettingsSection.chats => ChatsSection(app: app),
      SettingsSection.media => MediaSection(app: app),
      SettingsSection.appearance => AppearanceSection(app: app),
      SettingsSection.security => SecuritySection(app: app),
      SettingsSection.calls => CallsSection(app: app),
      SettingsSection.notifications => NotificationsSection(app: app),
      SettingsSection.account => AccountSection(app: app),
      SettingsSection.about => AboutSection(app: app),
    };

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.app});
  final YapApp app;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  SettingsSection _selected = SettingsSection.privacy;

  YapApp get app => widget.app;

  void _openPage(SettingsSection section) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => _SectionPage(app: app, section: section),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Adaptive(
      compact: (_) => _PhoneList(app: app, onOpen: _openPage),
      medium: (_) => _TwoPane(app: app, selected: _selected, onSelect: (s) => setState(() => _selected = s)),
      expanded: (_) => _TwoPane(app: app, selected: _selected, onSelect: (s) => setState(() => _selected = s)),
    );
  }
}

class _PhoneList extends StatelessWidget {
  const _PhoneList({required this.app, required this.onOpen});
  final YapApp app;
  final ValueChanged<SettingsSection> onOpen;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(SettingsStrings.settings)),
      body: ListView(
        padding: const EdgeInsets.only(bottom: YapSpace.xxl),
        children: [
          for (final s in sectionsFor(app))
            YapSettingsTile(
              key: ValueKey('settings-${s.name}'),
              title: s.title,
              subtitle: s.navHelp,
              icon: s.icon,
              onTap: () => onOpen(s),
            ),
        ],
      ),
    );
  }
}

class _TwoPane extends StatelessWidget {
  const _TwoPane({required this.app, required this.selected, required this.onSelect});
  final YapApp app;
  final SettingsSection selected;
  final ValueChanged<SettingsSection> onSelect;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(SettingsStrings.settings)),
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 280,
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: YapSpace.sm),
              children: [
                for (final s in sectionsFor(app))
                  ListTile(
                    key: ValueKey('settings-${s.name}'),
                    selected: s == selected,
                    selectedTileColor: context.yap.accentSoft,
                    leading: Icon(s.icon),
                    title: Text(s.title),
                    subtitle: Text(s.navHelp, maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => onSelect(s),
                  ),
              ],
            ),
          ),
          VerticalDivider(width: 1, color: context.yap.divider),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: KeyedSubtree(key: ValueKey(selected), child: sectionBody(app, selected))),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionPage extends StatelessWidget {
  const _SectionPage({required this.app, required this.section});
  final YapApp app;
  final SettingsSection section;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(section.title)),
      body: sectionBody(app, section),
    );
  }
}
