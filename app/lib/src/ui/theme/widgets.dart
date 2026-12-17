import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Round avatar with the first letter of a name on a colour that belongs to that name.
/// The colour is deterministic (see [memberColorFor]), so a person keeps their colour on every
/// device and in every chat.
class YapAvatar extends StatelessWidget {
  const YapAvatar({
    super.key,
    required this.name,
    this.size = medium,
    this.semanticLabel,
  });

  static const double small = 28;
  static const double medium = 40;
  static const double large = 56;

  final String name;
  final double size;

  /// Read out by screen readers. Defaults to [name].
  final String? semanticLabel;

  /// The one-letter initial for [name]. Empty names show "?".
  static String initialFor(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '?';
    return String.fromCharCode(trimmed.runes.first).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final background = memberColorFor(colors, name);
    final foreground = onColorFor(background);
    return Semantics(
      label: semanticLabel ?? name,
      image: true,
      child: ExcludeSemantics(
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: background, shape: BoxShape.circle),
          child: Text(
            initialFor(name),
            style: TextStyle(
              color: foreground,
              fontSize: size * 0.42,
              fontWeight: FontWeight.w600,
              height: 1,
            ),
          ),
        ),
      ),
    );
  }
}

/// Heading above a group of rows (settings, chat list sections).
class YapSectionHeader extends StatelessWidget {
  const YapSectionHeader({super.key, required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelMedium
        ?.copyWith(fontWeight: FontWeight.w600);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        YapSpace.lg,
        YapSpace.xl,
        YapSpace.lg,
        YapSpace.sm,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(header: true, child: Text(title, style: style)),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A settings row. Tappable rows go at least 56dp tall.
class YapSettingsTile extends StatelessWidget {
  const YapSettingsTile({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.trailing,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: icon == null ? null : Icon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle!),
      trailing:
          trailing ?? (onTap == null ? null : const Icon(Icons.chevron_right)),
      onTap: onTap,
    );
  }
}

/// A settings row with a switch. The whole row is the tap target.
class YapSwitchTile extends StatelessWidget {
  const YapSwitchTile({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      secondary: icon == null ? null : Icon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle!),
      value: value,
      onChanged: onChanged,
    );
  }
}

/// Shown where a list has nothing in it. Say what will appear here and how to start.
class YapEmptyState extends StatelessWidget {
  const YapEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(YapSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: context.yap.textMuted),
              const SizedBox(height: YapSpace.lg),
              Text(
                title,
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: YapSpace.sm),
              Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: context.yap.textMuted,
                ),
                textAlign: TextAlign.center,
              ),
              if (action != null) ...[
                const SizedBox(height: YapSpace.xl),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Surface with a hairline border. Give a tap handler to make it a button-like card.
class YapCard extends StatelessWidget {
  const YapCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(YapSpace.lg),
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final content = Padding(padding: padding, child: child);
    return Card(
      child: onTap == null ? content : InkWell(onTap: onTap, child: content),
    );
  }
}

/// Chat bubble shell: shape and colours only. The message logic lives in the chat screen.
/// Text inside inherits the bubble's on-colour through [DefaultTextStyle].
class YapBubble extends StatelessWidget {
  const YapBubble({
    super.key,
    required this.child,
    required this.mine,
    this.padding = const EdgeInsets.fromLTRB(12, 8, 12, 8),
  });

  final Widget child;

  /// Own messages sit on the accent, on the right. Others sit on the raised surface, on the left.
  final bool mine;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final fg = mine ? colors.onBubbleMine : colors.onBubbleTheirs;
    const r = Radius.circular(YapRadius.bubble);
    const tail = Radius.circular(YapRadius.xs);
    return DefaultTextStyle.merge(
      style: TextStyle(color: fg),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: mine ? colors.bubbleMine : colors.bubbleTheirs,
          borderRadius: BorderRadius.only(
            topLeft: r,
            topRight: r,
            bottomLeft: mine ? r : tail,
            bottomRight: mine ? tail : r,
          ),
        ),
        child: child,
      ),
    );
  }
}

/// Small rounded label, for counts ("3"), states ("Read") or tags.
class PillBadge extends StatelessWidget {
  const PillBadge({
    super.key,
    required this.label,
    this.background,
    this.foreground,
  });

  final String label;
  final Color? background;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: YapSpace.sm,
        vertical: YapSpace.xxs + 1,
      ),
      decoration: BoxDecoration(
        color: background ?? colors.accent,
        borderRadius: BorderRadius.circular(YapRadius.pill),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: foreground ?? colors.onAccent,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
