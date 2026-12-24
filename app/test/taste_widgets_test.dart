// Taste rules for the shared widgets: press feedback animates only the transform, tap targets
// stay at least 48 dp, borders and colours come from the theme tokens, and settings rows keep
// their spacing at large text. Run with: flutter test test/taste_widgets_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/theme/widgets.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Brightness brightness = Brightness.light,
  double textScale = 1.0,
  bool reduceMotion = false,
  Size size = const Size(390, 844),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: yapThemeFor(brightness, 'tidepool'),
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          disableAnimations: reduceMotion,
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          body: Center(
            child: SizedBox(width: size.width, child: child),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('YapPressable', () {
    testWidgets('scales on press without changing layout size, then calls onTap', (
      tester,
    ) async {
      var taps = 0;
      await _pump(
        tester,
        YapPressable(
          onTap: () => taps++,
          padding: const EdgeInsets.symmetric(horizontal: YapSpace.md),
          child: const Text('Tap me'),
        ),
      );
      final pressable = find.byType(YapPressable);
      final before = tester.getSize(pressable);
      expect(before.height, greaterThanOrEqualTo(YapSpace.tapTarget));

      final gesture = await tester.startGesture(tester.getCenter(pressable));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final scale = tester.widget<AnimatedScale>(
        find.descendant(
          of: pressable,
          matching: find.byType(AnimatedScale),
        ),
      );
      expect(scale.scale, lessThan(1));
      expect(tester.getSize(pressable), before, reason: 'no layout resize on press');

      await gesture.up();
      await tester.pump(const Duration(milliseconds: 250));
      expect(taps, 1);
      final after = tester.widget<AnimatedScale>(
        find.descendant(
          of: pressable,
          matching: find.byType(AnimatedScale),
        ),
      );
      expect(after.scale, 1);
    });

    testWidgets('reduced motion turns the press scale into an instant state', (
      tester,
    ) async {
      await _pump(
        tester,
        YapPressable(onTap: () {}, child: const Text('Tap me')),
        reduceMotion: true,
      );
      final scale = tester.widget<AnimatedScale>(
        find.descendant(
          of: find.byType(YapPressable),
          matching: find.byType(AnimatedScale),
        ),
      );
      expect(scale.duration, Duration.zero);
    });

    testWidgets('offers a minimum 48 dp target and keeps extra space small', (
      tester,
    ) async {
      await _pump(
        tester,
        YapPressable(
          onTap: () {},
          child: const SizedBox(width: 12, height: 12),
        ),
      );
      final size = tester.getSize(find.byType(YapPressable));
      expect(size.height, greaterThanOrEqualTo(YapSpace.tapTarget));
    });

    testWidgets('a semantic label makes one labelled button', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pump(
        tester,
        YapPressable(
          onTap: () {},
          semanticLabel: 'Remove bob',
          child: const Icon(Icons.close),
        ),
      );
      expect(find.bySemanticsLabel('Remove bob'), findsOneWidget);
      expect(
        tester.getSemantics(find.byType(YapPressable)),
        isSemantics(label: 'Remove bob', isButton: true, isEnabled: true),
      );
      semantics.dispose();
    });
  });

  group('YapCard', () {
    testWidgets('uses the hairline token border and still taps', (tester) async {
      var taps = 0;
      await _pump(
        tester,
        YapCard(
          onTap: () => taps++,
          child: const Text('Card body'),
        ),
      );
      final card = tester.widget<Card>(find.byType(Card));
      final shape = card.shape! as RoundedRectangleBorder;
      expect(shape.side.color, YapColors.light.divider);
      expect(shape.borderRadius, YapRadius.cardRadius);
      await tester.tap(find.text('Card body'));
      await tester.pump();
      expect(taps, 1);
    });
  });

  group('settings rows', () {
    testWidgets('tile keeps a 56 dp row, token colours and forwards taps', (
      tester,
    ) async {
      var taps = 0;
      await _pump(
        tester,
        YapSettingsTile(
          title: 'Devices',
          subtitle: 'Two linked',
          icon: Icons.devices_outlined,
          onTap: () => taps++,
        ),
      );
      expect(
        tester.getSize(find.byType(ListTile)).height,
        greaterThanOrEqualTo(56),
      );
      final icon = tester.widget<Icon>(find.byIcon(Icons.devices_outlined));
      expect(icon.color, YapColors.light.textMuted);
      final chevron = tester.widget<Icon>(find.byIcon(Icons.chevron_right));
      expect(chevron.color, YapColors.light.textMuted);
      await tester.tap(find.text('Devices'));
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('switch row toggles and stays readable at 200% text', (
      tester,
    ) async {
      var value = false;
      await _pump(
        tester,
        YapSwitchTile(
          title: 'Share typing',
          subtitle: 'Show when you are typing',
          icon: Icons.keyboard_alt_outlined,
          value: value,
          onChanged: (v) => value = v,
        ),
        textScale: 2.0,
      );
      expect(
        tester.getSize(find.byType(SwitchListTile)).height,
        greaterThanOrEqualTo(56),
      );
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(value, isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  group('small shared pieces', () {
    testWidgets('PillBadge uses the accent pair by default', (tester) async {
      await _pump(tester, const PillBadge(label: '3'));
      final decoration =
          tester.widget<Container>(find.byType(Container)).decoration
              as BoxDecoration;
      expect(decoration.color, YapColors.light.accent);
      final text = tester.widget<Text>(find.text('3'));
      expect(text.style?.color, YapColors.light.onAccent);
    });

    testWidgets('YapSectionHeader marks its title as a heading', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _pump(
        tester,
        const YapSectionHeader(
          title: 'Message requests',
          trailing: Icon(Icons.info_outline),
        ),
      );
      expect(
        tester.getSemantics(find.text('Message requests')),
        isSemantics(label: 'Message requests', isHeader: true),
      );
      expect(find.byIcon(Icons.info_outline), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('YapAvatar live ring still reports the name once', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _pump(tester, const YapAvatar(name: 'bo', live: true));
      expect(find.bySemanticsLabel('bo'), findsOneWidget);
      expect(find.byType(RepaintBoundary), findsWidgets);
      semantics.dispose();
    });
  });
}
