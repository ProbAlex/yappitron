// The building blocks of the settings screens: inset groups of rows, each row with a tinted
// rounded-square icon, a trailing value or chevron, and optional helper text under the group.
// Rows are ListTiles, so their accessible names stay "Title, subtitle".

import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

/// The colour family of a row's icon. Keeps the icons calm and on the palette.
enum SettingsTone { accent, success, warning, muted, danger }

extension SettingsToneColor on SettingsTone {
  Color colorIn(YapColors c) => switch (this) {
        SettingsTone.accent => c.accent,
        SettingsTone.success => c.success,
        SettingsTone.warning => c.warning,
        SettingsTone.muted => c.textMuted,
        SettingsTone.danger => c.danger,
      };
}

/// Implemented by settings rows that may display a leading [SettingsIcon], so [SettingsGroup]
/// aligns inter-row dividers with the title column.
abstract interface class SettingsIconRow implements Widget {
  bool get hasSettingsIcon;
}

/// A rounded square with a soft tint and the icon in the tone's colour. Decorative: the row's
/// title is what a screen reader reads.
class SettingsIcon extends StatelessWidget {
  const SettingsIcon({super.key, required this.icon, this.tone = SettingsTone.accent});

  final IconData icon;
  final SettingsTone tone;

  @override
  Widget build(BuildContext context) {
    final color = tone.colorIn(context.yap);
    return ExcludeSemantics(
      child: Container(
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color.withAlpha(0x26),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, size: 19, color: color),
      ),
    );
  }
}

/// An inset group: a rounded card on the surface with hairline separators between its rows.
/// [header] sits above the card, [footer] below it in muted text.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    required this.children,
    this.header,
    this.footer,
    this.destructive = false,
  });

  final List<Widget> children;
  final String? header;
  final String? footer;

  /// A group of dangerous actions. It is drawn the same way; its rows carry the danger colour.
  final bool destructive;

  static bool _hasIcon(Widget w) => w is SettingsIconRow && w.hasSettingsIcon;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        final indent = (_hasIcon(children[i - 1]) && _hasIcon(children[i]))
            ? 58.0
            : YapSpace.lg;
        rows.add(Divider(height: 1, thickness: 0.5, indent: indent, color: c.divider));
      }
      rows.add(children[i]);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.xl, YapSpace.lg, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header != null)
            Padding(
              padding: const EdgeInsets.only(left: YapSpace.sm, bottom: YapSpace.sm),
              child: Semantics(
                header: true,
                child: Text(
                  header!,
                  style: theme.textTheme.labelLarge?.copyWith(color: c.textMuted, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          // A Material, not a DecoratedBox: the rows are ListTiles, and their ink must paint on
          // the nearest Material.
          Material(
            color: c.surface,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(YapRadius.md),
              side: BorderSide(color: c.divider, width: 0.6),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: rows,
            ),
          ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(YapSpace.sm, YapSpace.sm, YapSpace.sm, 0),
              child: Text(footer!, style: theme.textTheme.bodySmall?.copyWith(color: c.textMuted)),
            ),
        ],
      ),
    );
  }
}

/// A row in a [SettingsGroup]. Tappable rows show a chevron unless [trailing] is set.
class SettingsRow extends StatelessWidget implements SettingsIconRow {
  const SettingsRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.tone = SettingsTone.accent,
    this.trailing,
    this.onTap,
    this.destructive = false,
    this.selected = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final SettingsTone tone;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// Red title text, for sign out, delete and clear.
  final bool destructive;
  final bool selected;

  @override
  bool get hasSettingsIcon => icon != null;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final titleColor = destructive
        ? c.danger
        : selected
        ? c.onAccentSoft
        : c.text;
    return ListTile(
      minTileHeight: 56,
      contentPadding: const EdgeInsets.symmetric(horizontal: YapSpace.lg, vertical: YapSpace.xs),
      horizontalTitleGap: YapSpace.md,
      selected: selected,
      selectedTileColor: c.accentSoft,
      selectedColor: c.onAccentSoft,
      leading: icon == null
          ? null
          : SettingsIcon(icon: icon!, tone: destructive ? SettingsTone.danger : tone),
      title: Text(
        title,
        style: theme.textTheme.bodyLarge?.copyWith(
          color: titleColor,
          fontWeight: selected ? FontWeight.w600 : null,
        ),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: selected ? c.onAccentSoft : c.textMuted,
              ),
            ),
      trailing: trailing ??
          (onTap == null
              ? null
              : Icon(
                  Icons.chevron_right,
                  size: 22,
                  color: selected ? c.onAccentSoft : c.textMuted,
                )),
      onTap: onTap,
    );
  }
}

/// A row with a switch. The whole row is the tap target.
class SettingsSwitchRow extends StatelessWidget implements SettingsIconRow {
  const SettingsSwitchRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
    this.tone = SettingsTone.accent,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final SettingsTone tone;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  bool get hasSettingsIcon => icon != null;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    return SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: YapSpace.lg, vertical: YapSpace.xs),
      secondary: icon == null ? null : SettingsIcon(icon: icon!, tone: tone),
      title: Text(title, style: theme.textTheme.bodyLarge?.copyWith(color: c.text)),
      subtitle: subtitle == null
          ? null
          : Text(subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: c.textMuted)),
      value: value,
      onChanged: onChanged,
    );
  }
}
