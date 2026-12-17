// The app root: theme mode from the preference, and the startup failure screen.
// Run with: flutter test test/ui_app_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/state/settings.dart';
import 'package:yappitron/src/ui/app.dart';
import 'package:yappitron/src/ui/strings/auth.dart';

import 'ui_test_harness.dart';

void main() {
  test('the theme preference maps to the theme mode', () {
    expect(themeModeFor(ThemePreference.system), ThemeMode.system);
    expect(themeModeFor(ThemePreference.light), ThemeMode.light);
    expect(themeModeFor(ThemePreference.dark), ThemeMode.dark);
  });

  for (final entry in const {
    'phone 360x740': phoneSmall,
    'desktop 1280x800': desktop,
  }.entries) {
    testWidgets('startup failure at ${entry.key}, large text', (tester) async {
      await pumpAt(
        tester,
        entry.value,
        const YapRoot(app: null, startupError: 'database is locked'),
      );
      expect(tester.takeException(), isNull);
      expect(find.text(AuthStrings.startupFailed), findsOneWidget);
      expect(find.text(AuthStrings.startupHelp), findsOneWidget);
      expect(find.text('database is locked'), findsOneWidget);
    });
  }
}
