// Dialogs that belong to a call: the desktop screen picker. Shown above the navigator, so the
// call overlay (which sits above it too) can open them.

import 'package:material_ui/material_ui.dart';

import '../strings/calls.dart';
import '../theme/theme.dart';

/// The navigator of the whole app (set in app.dart), used to open dialogs from the call overlay.
final GlobalKey<NavigatorState> yapNavigatorKey = GlobalKey<NavigatorState>();

/// Lists the screens that can be shared; resolves to the chosen id, or null when cancelled.
Future<String?> pickScreenDialog(
  List<({String id, String name})> sources,
) async {
  final context = yapNavigatorKey.currentContext;
  if (context == null) return sources.first.id;
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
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
                onTap: () => Navigator.of(context).pop(s.id),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text(CallText.cancel),
        ),
      ],
    ),
  );
}
