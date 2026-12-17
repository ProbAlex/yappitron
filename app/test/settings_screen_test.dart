// Widget tests for the settings screens and the app lock. They pump the real screens at phone
// (390x844) and desktop (1280x800) sizes and check that nothing overflows, that every section can
// be opened, and that the lock asks for the PIN. Needs the core (cargo build -p yap-ffi).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/settings.dart';
import 'package:yappitron/src/ui/settings/app_lock.dart';
import 'package:yappitron/src/ui/settings/settings_screen.dart';
import 'package:yappitron/src/ui/settings/settings_widgets.dart';
import 'package:yappitron/src/ui/strings/settings.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

late YapCore core;

/// A signed-in app that talks to nothing: requests fail at once, which the screens must show.
YapApp makeApp() {
  final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://127.0.0.1:9', deviceLabel: 'Test device');
  app.phase = Phase.signedIn;
  app.username = 'e2etester';
  return app;
}

Future<void> useSize(WidgetTester tester, Size logical) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = logical;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Pump [home] in the app's theme, with the text scale forced to [textScale].
Future<void> pumpApp(WidgetTester tester, Widget home, {double textScale = 1}) async {
  await tester.pumpWidget(MaterialApp(
    theme: yapTheme(Brightness.light),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: home,
  ));
  await tester.pump(const Duration(milliseconds: 50));
}

void expectNoErrors(WidgetTester tester, String where) {
  final e = tester.takeException();
  expect(e, isNull, reason: 'an error while $where');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  for (final size in const [Size(390, 844), Size(1280, 800)]) {
    group('settings at ${size.width.toInt()}x${size.height.toInt()}', () {
      testWidgets('the section list shows every section', (tester) async {
        await useSize(tester, size);
        final app = makeApp();
        await pumpApp(tester, SettingsScreen(app: app));
        expectNoErrors(tester, 'building the section list');
        for (final s in SettingsSection.values) {
          expect(find.byKey(ValueKey('settings-${s.name}')), findsOneWidget, reason: s.name);
        }
        app.dispose();
      });

      testWidgets('every section lays out at the normal and the largest text size', (tester) async {
        for (final scale in const [1.0, 1.6]) {
          await useSize(tester, size);
          final app = makeApp();
          for (final s in SettingsSection.values) {
            await pumpApp(
              tester,
              Scaffold(appBar: AppBar(title: Text(s.name)), body: sectionBody(app, s)),
              textScale: scale,
            );
            expectNoErrors(tester, '${s.name} at ${size.width}x${size.height}, text $scale');
          }
          app.dispose();
        }
      });
    });
  }

  testWidgets('on a phone, a section opens as its own page', (tester) async {
    await useSize(tester, const Size(390, 844));
    final app = makeApp();
    await pumpApp(tester, SettingsScreen(app: app));
    await tester.tap(find.byKey(const ValueKey('settings-appearance')));
    await tester.pumpAndSettle();
    expect(find.text(SettingsStrings.textSizeTitle), findsOneWidget);
    expect(find.text(SettingsStrings.reduceMotionTitle), findsOneWidget);
    expectNoErrors(tester, 'opening appearance');
    app.dispose();
  });

  testWidgets('on desktop, the sections sit beside the chosen one', (tester) async {
    await useSize(tester, const Size(1280, 800));
    final app = makeApp();
    await pumpApp(tester, SettingsScreen(app: app));
    expect(find.byKey(const ValueKey('settings-privacy')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-chats')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(SettingsStrings.enterSendsTitle), findsOneWidget);
    expectNoErrors(tester, 'switching to chats');
    app.dispose();
  });

  testWidgets('a choice opens a dialog, and picking an option changes the setting', (tester) async {
    await useSize(tester, const Size(390, 844));
    final app = makeApp();
    await pumpApp(tester, Scaffold(body: sectionBody(app, SettingsSection.appearance)));
    expect(app.settings.theme, ThemePreference.system);
    await tester.tap(find.byType(ChoiceTile<ThemePreference>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(SettingsStrings.themeDark));
    await tester.pumpAndSettle();
    expect(app.settings.theme, ThemePreference.dark);
    expectNoErrors(tester, 'choosing a theme');
    app.dispose();
  });

  testWidgets('the app lock asks for the PIN, refuses a wrong one, and opens for the right one', (tester) async {
    await useSize(tester, const Size(390, 844));
    final app = makeApp();
    await app.device.setPin('1357');
    await tester.pumpWidget(MaterialApp(
      theme: yapTheme(Brightness.light),
      home: AppLockGate(app: app, child: const Text('the chats')),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text(SettingsStrings.lockEnterPin), findsOneWidget);
    expect(find.text('the chats'), findsOneWidget, reason: 'the chats sit underneath the lock');

    await tester.enterText(find.byType(TextField), '0000');
    await tester.tap(find.text(SettingsStrings.unlock));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(SettingsStrings.pinWrong), findsOneWidget);
    expect(find.text(SettingsStrings.lockEnterPin), findsOneWidget);

    await tester.enterText(find.byType(TextField), '1357');
    await tester.tap(find.text(SettingsStrings.unlock));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(SettingsStrings.lockEnterPin), findsNothing);
    expectNoErrors(tester, 'unlocking');
    app.dispose();
  });
}
