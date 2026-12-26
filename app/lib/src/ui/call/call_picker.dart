// Dialogs that belong to a call: the desktop screen picker. Rendered inside the call overlay's
// own [Overlay] so it always appears above the fullscreen [CallScreen] rather than behind it on
// the app's Navigator.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../strings/calls.dart';
import '../theme/theme.dart';

/// The navigator of the whole app (set in app.dart), used for push navigation and dialog fallback.
final GlobalKey<NavigatorState> yapNavigatorKey = GlobalKey<NavigatorState>();

/// Lists the screens that can be shared inside the nearest [Overlay] (above [CallScreen]),
/// resolving to the chosen id or null when cancelled.
Future<String?> pickCallScreenSource(
  BuildContext context,
  List<({String id, String name})> sources,
) {
  if (sources.isEmpty) return Future<String?>.value(null);
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) return pickScreenDialog(sources);
  final completer = Completer<String?>();
  var closed = false;
  late final OverlayEntry entry;
  void close([String? id]) {
    if (closed) return;
    closed = true;
    try {
      entry.remove();
    } finally {
      entry.dispose();
      if (!completer.isCompleted) completer.complete(id);
    }
  }
  final theme = Theme.of(context);
  entry = OverlayEntry(
    builder: (_) => Theme(
      data: theme,
      child: _ScreenPickerOverlay(
        sources: sources,
        onSelect: close,
        onCancel: () => close(null),
      ),
    ),
  );
  overlay.insert(entry);
  return completer.future;
}

/// Fallback dialog on [yapNavigatorKey] when no call-overlay [BuildContext] is available.
Future<String?> pickScreenDialog(
  List<({String id, String name})> sources,
) async {
  if (sources.isEmpty) return null;
  final context = yapNavigatorKey.currentContext;
  if (context == null) return sources.first.id;
  return showDialog<String>(
    context: context,
    builder: (context) => _ScreenPickerDialog(
      sources: sources,
      onSelect: (id) => Navigator.of(context).pop(id),
      onCancel: () => Navigator.of(context).pop(),
    ),
  );
}

class _ScreenPickerOverlay extends StatelessWidget {
  const _ScreenPickerOverlay({
    required this.sources,
    required this.onSelect,
    required this.onCancel,
  });

  final List<({String id, String name})> sources;
  final ValueChanged<String> onSelect;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return BlockSemantics(
      child: FocusScope(
        autofocus: true,
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.escape): onCancel,
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onCancel,
                child: ColoredBox(color: context.yap.scrim),
              ),
              Center(
                child: _ScreenPickerDialog(
                  sources: sources,
                  onSelect: onSelect,
                  onCancel: onCancel,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScreenPickerDialog extends StatelessWidget {
  const _ScreenPickerDialog({
    required this.sources,
    required this.onSelect,
    required this.onCancel,
  });

  final List<({String id, String name})> sources;
  final ValueChanged<String> onSelect;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text(CallText.pickScreen),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final s in sources)
              ListTile(
                leading: Icon(
                  Icons.desktop_windows_outlined,
                  color: context.yap.text,
                ),
                title: Text(s.name),
                onTap: () => onSelect(s.id),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: onCancel,
          child: const Text(CallText.cancel),
        ),
      ],
    );
  }
}
