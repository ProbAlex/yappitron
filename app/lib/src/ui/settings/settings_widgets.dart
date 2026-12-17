// Shared pieces of the settings screens: the scrolling column, choice rows that open a dialog,
// and the confirm dialog. Everything uses the theme tokens.

import 'package:material_ui/material_ui.dart';

import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';

/// A scrolling column of settings rows, centred and no wider than [YapLayout.maxContentWidth].
class SettingsList extends StatelessWidget {
  const SettingsList({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: YapLayout.maxContentWidth),
        child: ListView(
          padding: const EdgeInsets.only(bottom: YapSpace.xxl),
          children: children,
        ),
      ),
    );
  }
}

/// One option in a [ChoiceTile]. [help] is one sentence shown under the label in the dialog.
class ChoiceOption<T> {
  const ChoiceOption(this.value, this.label, [this.help]);
  final T value;
  final String label;
  final String? help;
}

/// A row that shows the current choice and opens a dialog to change it. [subtitle] says what the
/// setting changes. Works at any text size: the label is cut short, the dialog grows.
class ChoiceTile<T> extends StatelessWidget {
  const ChoiceTile({
    super.key,
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
    this.subtitle,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final T value;
  final List<ChoiceOption<T>> options;
  final ValueChanged<T> onChanged;
  final bool enabled;

  String get _currentLabel => options.where((o) => o.value == value).firstOrNull?.label ?? '';

  Future<void> _open(BuildContext context) async {
    final picked = await showDialog<({T value})>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        contentPadding: const EdgeInsets.fromLTRB(0, YapSpace.md, 0, 0),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final o in options)
                  ListTile(
                    selected: o.value == value,
                    leading: Icon(o.value == value ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                    title: Text(o.label),
                    subtitle: o.help == null ? null : Text(o.help!),
                    onTap: () => Navigator.pop(context, (value: o.value)),
                  ),
              ],
            ),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text(SettingsStrings.cancel))],
      ),
    );
    if (picked != null && picked.value != value) onChanged(picked.value);
  }

  @override
  Widget build(BuildContext context) {
    return YapSettingsTile(
      title: title,
      subtitle: subtitle,
      onTap: enabled ? () => _open(context) : null,
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 170),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                _currentLabel,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: context.yap.textMuted),
              ),
            ),
            const SizedBox(width: YapSpace.xs),
            Icon(Icons.unfold_more, size: 20, color: context.yap.textMuted),
          ],
        ),
      ),
    );
  }
}

/// A yes or no dialog. Returns true only when the confirming button is pressed.
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
  bool destructive = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text(SettingsStrings.cancel)),
        FilledButton(
          style: destructive ? FilledButton.styleFrom(backgroundColor: context.yap.danger, foregroundColor: context.yap.onDanger) : null,
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return ok == true;
}

/// Show [message] in a snackbar on the nearest scaffold.
void settingsSnack(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
}
