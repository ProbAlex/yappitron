// The settings screen. On a phone it is a large-title list of sections, each opening its own page
// with a back button. On a tablet or desktop it is two panes: the sections on the left, the chosen
// one on the right.
//
// The sections are one list of descriptors, [settingsSections]. To add a section, add one entry
// there and one section widget; the list, the phone pages and the wide layout pick it up.

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../strings/notifications.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import 'about_section.dart';
import 'account_section.dart';
import 'appearance_section.dart';
import 'avatar_picker_sheet.dart';
import 'chats_media_section.dart';
import 'notifications_section.dart';
import 'privacy_section.dart';
import 'security_section.dart';
import 'settings_group.dart';
import 'settings_widgets.dart';

/// One row of the section list and the body it opens.
class SettingsSectionInfo {
  const SettingsSectionInfo({
    required this.id,
    required this.title,
    required this.help,
    required this.icon,
    required this.tone,
    required this.build,
    this.visible = _always,
  });

  /// Stable id. It names the row key (`settings-<id>`) and the screenshots.
  final String id;
  final String title;

  /// One line under the title in the list.
  final String help;
  final IconData icon;
  final SettingsTone tone;

  /// Whether this row is offered on this device. Notifications is hidden where pushes cannot work.
  final bool Function(YapApp app) visible;

  /// The section body. [largeTitle] is set on phones, where the body is its own page.
  final Widget Function(YapApp app, String? largeTitle) build;
}

bool _always(YapApp app) => true;

/// Every section, in the order the list shows them.
final List<SettingsSectionInfo> settingsSections = [
  SettingsSectionInfo(
    id: 'privacy',
    title: SettingsStrings.privacy,
    help: SettingsStrings.privacyNav,
    icon: Icons.shield_outlined,
    tone: SettingsTone.accent,
    build: (app, t) => PrivacySection(app: app, largeTitle: t),
  ),
  SettingsSectionInfo(
    id: 'chats',
    title: SettingsStrings.chats,
    help: SettingsStrings.chatsNav,
    icon: Icons.chat_bubble_outline,
    tone: SettingsTone.success,
    build: (app, t) => ChatsSection(app: app, largeTitle: t),
  ),
  SettingsSectionInfo(
    id: 'media',
    title: SettingsStrings.media,
    help: SettingsStrings.mediaNav,
    icon: Icons.perm_media_outlined,
    tone: SettingsTone.warning,
    build: (app, t) => MediaSection(app: app, largeTitle: t),
  ),
  SettingsSectionInfo(
    id: 'appearance',
    title: SettingsStrings.appearance,
    help: SettingsStrings.appearanceNav,
    icon: Icons.palette_outlined,
    tone: SettingsTone.accent,
    build: (app, t) => AppearanceSection(app: app, largeTitle: t),
  ),
  SettingsSectionInfo(
    id: 'security',
    title: SettingsStrings.security,
    help: SettingsStrings.securityNav,
    icon: Icons.lock_outline,
    tone: SettingsTone.muted,
    build: (app, t) => SecuritySection(app: app, largeTitle: t),
  ),
  SettingsSectionInfo(
    id: 'calls',
    title: SettingsStrings.calls,
    help: SettingsStrings.callsNav,
    icon: Icons.call_outlined,
    tone: SettingsTone.success,
    build: (app, t) => CallsSection(app: app, largeTitle: t),
  ),
  SettingsSectionInfo(
    id: 'account',
    title: SettingsStrings.account,
    help: SettingsStrings.accountNav,
    icon: Icons.person_outline,
    tone: SettingsTone.accent,
    build: (app, t) => AccountSection(app: app, largeTitle: t),
  ),
  SettingsSectionInfo(
    id: 'about',
    title: SettingsStrings.about,
    help: SettingsStrings.aboutNav,
    icon: Icons.info_outline,
    tone: SettingsTone.muted,
    build: (app, t) => AboutSection(app: app, largeTitle: t),
  ),
  SettingsSectionInfo(
    id: 'notifications',
    title: NotificationsStrings.navTitle,
    help: NotificationsStrings.navHelp,
    icon: Icons.notifications_outlined,
    tone: SettingsTone.accent,
    visible: (app) => app.pushSupportedHere,
    build: (app, t) => NotificationsSection(app: app, largeTitle: t),
  ),
];

/// The rows this device offers, in [settingsSections] order.
List<SettingsSectionInfo> sectionsFor(YapApp app) => [
  for (final s in settingsSections)
    if (s.visible(app)) s,
];

/// The section with [id], or null.
SettingsSectionInfo? settingsSectionById(String id) =>
    settingsSections.where((s) => s.id == id).firstOrNull;

/// The body for one section. Each one listens to [app] itself.
Widget sectionBody(YapApp app, SettingsSectionInfo section, {String? largeTitle}) =>
    section.build(app, largeTitle);

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.app});
  final YapApp app;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String _selected = settingsSections.first.id;
  late Listenable _listenable = _merge(widget.app);

  static Listenable _merge(YapApp app) =>
      Listenable.merge([app.rootChanges, app.chatListChanges]);

  YapApp get app => widget.app;

  @override
  void didUpdateWidget(SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) _listenable = _merge(widget.app);
  }

  void _openPage(SettingsSectionInfo section) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => _SectionPage(app: app, section: section),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Adaptive(
      compact: (_) => _PhoneList(app: app, listenable: _listenable, onOpen: _openPage),
      medium: (_) => _TwoPane(app: app, listenable: _listenable, selected: _selected, onSelect: (id) => setState(() => _selected = id)),
      expanded: (_) => _TwoPane(app: app, listenable: _listenable, selected: _selected, onSelect: (id) => setState(() => _selected = id)),
    );
  }
}

/// The profile card at the top of the list: the avatar, the username and the encryption line.
class SettingsProfileCard extends StatelessWidget {
  const SettingsProfileCard({
    super.key,
    required this.username,
    this.onEditAvatar,
  });

  final String username;

  /// When set, tapping the avatar opens the profile picture picker and shows a camera badge.
  final VoidCallback? onEditAvatar;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final avatar = YapAvatar(name: username, size: YapAvatar.large);
    final Widget leading = onEditAvatar == null
        ? avatar
        : Material(
            type: MaterialType.transparency,
            child: Tooltip(
              message: SettingsStrings.changeProfilePicture,
              excludeFromSemantics: true,
              child: YapPressable(
                onTap: onEditAvatar,
                borderRadius: BorderRadius.circular(YapRadius.pill),
                semanticLabel: SettingsStrings.changeProfilePicture,
                child: SizedBox(
                  width: YapAvatar.large,
                  height: YapAvatar.large,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      avatar,
                      Positioned(
                        right: -2,
                        bottom: -2,
                        child: ExcludeSemantics(
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: c.accent,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: c.surface,
                                width: 2,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.camera_alt_outlined,
                              size: 13,
                              color: c.onAccent,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
    return Padding(
      padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.sm, YapSpace.lg, 0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(YapRadius.md),
          border: Border.all(color: c.divider, width: 0.6),
        ),
        child: Padding(
          padding: const EdgeInsets.all(YapSpace.lg),
          child: Row(
            children: [
              leading,
              const SizedBox(width: YapSpace.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      username.isEmpty ? '?' : username,
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: YapSpace.xxs),
                    Row(
                      children: [
                        ExcludeSemantics(child: Icon(Icons.lock_outline, size: 14, color: c.success)),
                        const SizedBox(width: YapSpace.xs),
                        Flexible(
                          child: Text(
                            SettingsStrings.profileEncrypted,
                            style: theme.textTheme.bodySmall?.copyWith(color: c.textMuted),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The section rows, in [settingsSections] order. [selected] marks one row (wide layout).
List<Widget> _sectionRows(
  BuildContext context, {
  required YapApp app,
  required ValueChanged<SettingsSectionInfo> onTap,
  String? selected,
}) {
  return [
    SettingsGroup(
      children: [
        for (final s in sectionsFor(app))
          SettingsRow(
            key: ValueKey('settings-${s.id}'),
            title: s.title,
            subtitle: s.help,
            icon: s.icon,
            tone: s.tone,
            selected: s.id == selected,
            onTap: () => onTap(s),
          ),
      ],
    ),
  ];
}

class _PhoneList extends StatelessWidget {
  const _PhoneList({required this.app, required this.listenable, required this.onOpen});
  final YapApp app;
  final Listenable listenable;
  final ValueChanged<SettingsSectionInfo> onOpen;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ListenableBuilder(
        listenable: listenable,
        builder: (context, _) => SettingsList(
          largeTitle: SettingsStrings.settings,
          children: [
            SettingsProfileCard(
              username: app.username ?? '',
              onEditAvatar: () => showAvatarPickerSheet(context, app),
            ),
            ..._sectionRows(context, app: app, onTap: onOpen),
          ],
        ),
      ),
    );
  }
}

class _TwoPane extends StatelessWidget {
  const _TwoPane({required this.app, required this.listenable, required this.selected, required this.onSelect});
  final YapApp app;
  final Listenable listenable;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final section = settingsSectionById(selected) ?? settingsSections.first;
    return Scaffold(
      appBar: AppBar(title: const Text(SettingsStrings.settings)),
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 300,
            child: ListenableBuilder(
              listenable: listenable,
              builder: (context, _) => ListView(
                padding: const EdgeInsets.only(bottom: YapSpace.xxl),
                children: [
                  SettingsProfileCard(
                    username: app.username ?? '',
                    onEditAvatar: () => showAvatarPickerSheet(context, app),
                  ),
                  ..._sectionRows(
                    app: app,
                    context,
                    selected: selected,
                    onTap: (s) => onSelect(s.id),
                  ),
                ],
              ),
            ),
          ),
          VerticalDivider(width: 1, color: context.yap.divider),
          Expanded(
            child: KeyedSubtree(key: ValueKey(selected), child: sectionBody(app, section)),
          ),
        ],
      ),
    );
  }
}

class _SectionPage extends StatelessWidget {
  const _SectionPage({required this.app, required this.section});
  final YapApp app;
  final SettingsSectionInfo section;

  @override
  Widget build(BuildContext context) {
    // The section draws its own large title and back button (see SettingsList).
    return Scaffold(body: sectionBody(app, section, largeTitle: section.title));
  }
}
