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
import 'package:yappitron/src/state/settings_device.dart';
import 'package:yappitron/src/ui/settings/accent_picker.dart';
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
        for (final s in sectionsFor(app)) {
          expect(find.byKey(ValueKey('settings-${s.id}')), findsOneWidget, reason: s.id);
        }
        app.dispose();
      });

      testWidgets('every section lays out at the normal and the largest text size', (tester) async {
        for (final scale in const [1.0, 2.0]) {
          await useSize(tester, size);
          final app = makeApp();
          for (final s in sectionsFor(app)) {
            await pumpApp(
              tester,
              Scaffold(appBar: AppBar(title: Text(s.title)), body: sectionBody(app, s)),
              textScale: scale,
            );
            expectNoErrors(tester, '${s.id} at ${size.width}x${size.height}, text $scale');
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
    await pumpApp(tester, Scaffold(body: sectionBody(app, settingsSectionById('appearance')!)));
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

  testWidgets('app lock PIN field supports long-press selection above Navigator without Overlay error', (tester) async {
    await useSize(tester, const Size(390, 844));
    final app = makeApp();
    await app.device.setPin('1357');
    // Mount AppLockGate inside MaterialApp.builder (above the Navigator), matching YapRoot.
    await tester.pumpWidget(MaterialApp(
      theme: yapTheme(Brightness.light),
      builder: (context, child) => AppLockGate(app: app, child: child!),
      home: const Scaffold(body: Center(child: Text('the chats'))),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text(SettingsStrings.lockEnterPin), findsOneWidget);

    final pinField = find.byType(TextField);
    expect(Overlay.maybeOf(tester.element(pinField)), isNotNull);
    expect(Material.maybeOf(tester.element(pinField)), isNotNull);
    await tester.enterText(pinField, '1357');
    await tester.pump();
    await tester.longPress(pinField);
    await tester.pump(const Duration(milliseconds: 100));
    tester.state<EditableTextState>(find.byType(EditableText)).showToolbar();
    await tester.pump(const Duration(milliseconds: 200));
    expectNoErrors(tester, 'long-pressing and opening selection toolbar on the PIN field');

    await tester.tap(find.text(SettingsStrings.unlock));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(SettingsStrings.lockEnterPin), findsNothing);
    expectNoErrors(tester, 'unlocking after PIN text selection');
    app.dispose();
  });

  testWidgets('app lock survives repeated lock -> unlock -> lock -> unlock cycles cleanly', (tester) async {
    await useSize(tester, const Size(390, 844));
    final app = makeApp();
    await app.device.setPin('1357');
    await app.device.setLockTimeout(LockTimeout.immediately);

    var rebuildCount = 0;
    Widget buildRoot() => MaterialApp(
      theme: yapTheme(Brightness.light),
      builder: (context, child) => AppLockGate(app: app, child: child!),
      home: Scaffold(body: Center(child: Text('the chats $rebuildCount'))),
    );

    await tester.pumpWidget(buildRoot());
    await tester.pump(const Duration(milliseconds: 50));

    for (var cycle = 0; cycle < 3; cycle++) {
      expect(find.text(SettingsStrings.lockEnterPin), findsOneWidget, reason: 'locked in cycle $cycle');

      // Force a parent rebuild while locked to exercise _LockOverlayState.didUpdateWidget.
      rebuildCount++;
      await tester.pumpWidget(buildRoot());
      await tester.pump(const Duration(milliseconds: 20));
      expectNoErrors(tester, 'rebuilding while locked (cycle $cycle)');

      await tester.enterText(find.byType(TextField), '1357');
      await tester.tap(find.text(SettingsStrings.unlock));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(SettingsStrings.lockEnterPin), findsNothing, reason: 'unlocked in cycle $cycle');
      expectNoErrors(tester, 'unlocking in cycle $cycle');

      if (cycle < 2) {
        // Background and resume to re-trigger the lock.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(milliseconds: 20));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump(const Duration(milliseconds: 50));
        expectNoErrors(tester, 're-locking after cycle $cycle');
      }
    }

    await tester.pumpWidget(const SizedBox.shrink());
    expectNoErrors(tester, 'disposing after repeated lock/unlock cycles');
    app.dispose();
  });

  testWidgets('picking an accent palette re-themes the app and stores the choice', (tester) async {
    await useSize(tester, const Size(390, 844));
    final app = makeApp();
    await tester.pumpWidget(ListenableBuilder(
      listenable: app,
      builder: (context, _) => MaterialApp(
        theme: yapThemeFor(Brightness.light, app.settings.accent),
        home: Scaffold(body: sectionBody(app, settingsSectionById('appearance')!)),
      ),
    ));
    await tester.pumpAndSettle();
    final before = Theme.of(tester.element(find.byType(AccentPicker))).extension<YapColors>()!.accent;

    await tester.tap(find.byKey(const ValueKey('accent-dusk')));
    await tester.pumpAndSettle();

    expect(app.settings.accent, 'dusk');
    final after = Theme.of(tester.element(find.byType(AccentPicker))).extension<YapColors>()!.accent;
    expect(after, paletteFor('dusk').light.accent);
    expect(after, isNot(before));
    expect(find.bySemanticsLabel('Dusk, selected'), findsOneWidget);
    expectNoErrors(tester, 'picking a palette');
    app.dispose();
  });

  testWidgets('photo quality is stored and survives a settings round trip', (tester) async {
    // A tall view, so the rows sit on screen to be tapped without scrolling.
    await useSize(tester, const Size(390, 1600));
    final app = makeApp();
    await pumpApp(tester, Scaffold(body: sectionBody(app, settingsSectionById('media')!)));
    expect(app.settings.photoQuality, PhotoQuality.standard);
    final quality = find.byType(ChoiceTile<PhotoQuality>);
    await tester.ensureVisible(quality);
    await tester.tap(find.text(SettingsStrings.photoQualityTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(SettingsStrings.photoOriginal));
    await tester.pumpAndSettle();
    expect(app.settings.photoQuality, PhotoQuality.original);
    expect(AppSettings.fromJson(app.settings.toJson()).photoQuality, PhotoQuality.original);
    app.dispose();
  });

  testWidgets('haptics and sounds switches store their settings', (tester) async {
    await useSize(tester, const Size(390, 1600));
    final app = makeApp();
    await pumpApp(tester, Scaffold(body: sectionBody(app, settingsSectionById('appearance')!)));
    expect(app.settings.haptics, isTrue);
    expect(app.settings.sounds, isFalse);
        await tester.tap(find.widgetWithText(SwitchListTile, SettingsStrings.hapticsTitle));
    await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(SwitchListTile, SettingsStrings.soundsTitle));
    await tester.pumpAndSettle();
    expect(app.settings.haptics, isFalse);
    expect(app.settings.sounds, isTrue);
    app.dispose();
  });
}
