// Shared pieces of the settings screens: the scrolling page (with an optional large title), the
// choice row that opens a sheet, and the confirm sheet. Everything uses the theme tokens.

import 'package:material_ui/material_ui.dart';

import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/yap_sheet.dart';
import 'settings_group.dart';

/// A scrolling settings page. With [largeTitle] it opens with a large title and a back button
/// (phones, one section per page). Content is centred and no wider than [YapLayout.maxContentWidth].
class SettingsList extends StatelessWidget {
  const SettingsList({super.key, required this.children, this.largeTitle});

  final List<Widget> children;
  final String? largeTitle;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: [
        if (largeTitle != null)
          SliverAppBar.large(title: Text(largeTitle!), pinned: true),
        SliverToBoxAdapter(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: YapLayout.maxContentWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: YapSpace.xxxl)),
      ],
    );
  }
}

/// One option in a [ChoiceTile]. [help] is one sentence shown under the label in the sheet.
class ChoiceOption<T> {
  const ChoiceOption(this.value, this.label, [this.help]);
  final T value;
  final String label;
  final String? help;
}

/// A row that shows the current choice and opens a sheet to change it. [subtitle] says what the
/// setting changes. The value is cut short on narrow screens; the sheet grows to fit.
class ChoiceTile<T> extends StatelessWidget implements SettingsIconRow {
  const ChoiceTile({
    super.key,
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
    this.subtitle,
    this.icon,
    this.tone = SettingsTone.accent,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final SettingsTone tone;
  final T value;
  final List<ChoiceOption<T>> options;
  final ValueChanged<T> onChanged;
  final bool enabled;

  @override
  bool get hasSettingsIcon => icon != null;

  String get _currentLabel => options.where((o) => o.value == value).firstOrNull?.label ?? '';

  Future<void> _open(BuildContext context) async {
    final picked = await YapSheet.show<({T value})>(
      context,
      builder: (context) => _ChoiceSheet<T>(title: title, value: value, options: options),
    );
    if (picked != null && picked.value != value) onChanged(picked.value);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return SettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      tone: tone,
      onTap: enabled ? () => _open(context) : null,
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 160),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                _currentLabel,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: c.textMuted),
              ),
            ),
            const SizedBox(width: YapSpace.xs),
            Icon(Icons.unfold_more, size: 20, color: c.textMuted),
          ],
        ),
      ),
    );
  }
}

/// The options of a [ChoiceTile]. Picking one closes the sheet with that value.
class _ChoiceSheet<T> extends StatelessWidget {
  const _ChoiceSheet({required this.title, required this.value, required this.options});
  final String title;
  final T value;
  final List<ChoiceOption<T>> options;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.sm, YapSpace.lg, YapSpace.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: theme.textTheme.titleLarge),
          ),
          const SizedBox(height: YapSpace.md),
          for (final o in options)
            ListTile(
              selected: o.value == value,
              selectedTileColor: c.accentSoft.withAlpha(0x66),
              contentPadding: const EdgeInsets.symmetric(horizontal: YapSpace.sm),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(YapRadius.md)),
              leading: Icon(
                o.value == value ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                color: o.value == value ? c.accent : c.textMuted,
              ),
              title: Text(o.label),
              subtitle: o.help == null ? null : Text(o.help!),
              onTap: () => Navigator.pop(context, (value: o.value)),
            ),
          const SizedBox(height: YapSpace.xs),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text(SettingsStrings.cancel),
          ),
        ],
      ),
    );
  }
}

/// A yes or no sheet. Returns true only when the confirming button is pressed. Destructive
/// actions use the danger colour on the button.
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
  bool destructive = false,
}) async {
  final ok = await YapSheet.show<bool>(
    context,
    builder: (context) => _ConfirmSheet(
      title: title,
      body: body,
      action: action,
      destructive: destructive,
    ),
  );
  return ok == true;
}

class _ConfirmSheet extends StatelessWidget {
  const _ConfirmSheet({
    required this.title,
    required this.body,
    required this.action,
    required this.destructive,
  });

  final String title;
  final String body;
  final String action;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.sm, YapSpace.lg, YapSpace.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: theme.textTheme.titleLarge),
          ),
          const SizedBox(height: YapSpace.sm),
          Text(body, style: theme.textTheme.bodyMedium),
          const SizedBox(height: YapSpace.xl),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onDanger)
                : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
          const SizedBox(height: YapSpace.sm),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text(SettingsStrings.cancel),
          ),
        ],
      ),
    );
  }
}

/// Show [message] in a snackbar on the nearest scaffold.
void settingsSnack(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
}
