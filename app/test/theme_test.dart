// Tests for the design tokens and theme. They need no Rust core and run with:
//   flutter test test/theme_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/theme/widgets.dart';

/// WCAG contrast ratio between two colours.
double contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  group('theme', () {
    for (final brightness in Brightness.values) {
      test('builds for $brightness', () {
        final theme = yapTheme(brightness);
        expect(theme.brightness, brightness);
        expect(theme.colorScheme.brightness, brightness);
        expect(theme.extension<YapColors>(), YapColors.of(brightness));
        expect(theme.scaffoldBackgroundColor, YapColors.of(brightness).canvas);
        expect(
          theme.filledButtonTheme.style?.minimumSize?.resolve({}),
          const Size(48, 48),
        );
      });
    }

    testWidgets('context.yap reads the colours of the theme in use', (
      tester,
    ) async {
      late YapColors seen;
      await tester.pumpWidget(
        MaterialApp(
          theme: yapTheme(Brightness.dark),
          home: Builder(
            builder: (context) {
              seen = context.yap;
              return const SizedBox();
            },
          ),
        ),
      );
      expect(seen.brightness, Brightness.dark);
    });
  });

  group('contrast (WCAG AA for text, 4.5:1)', () {
    for (final brightness in Brightness.values) {
      test('text pairs in $brightness', () {
        final c = YapColors.of(brightness);
        final pairs = <String, (Color, Color)>{
          'text on canvas': (c.text, c.canvas),
          'text on surface': (c.text, c.surface),
          'text on raised': (c.text, c.surfaceRaised),
          'muted on canvas': (c.textMuted, c.canvas),
          'muted on surface': (c.textMuted, c.surface),
          'muted on raised': (c.textMuted, c.surfaceRaised),
          'accent on canvas': (c.accent, c.canvas),
          'accent on surface': (c.accent, c.surface),
          'on accent': (c.onAccent, c.accent),
          'on accent soft': (c.onAccentSoft, c.accentSoft),
          'own bubble text': (c.onBubbleMine, c.bubbleMine),
          'their bubble text': (c.onBubbleTheirs, c.bubbleTheirs),
          'success on surface': (c.success, c.surface),
          'on success': (c.onSuccess, c.success),
          'warning on surface': (c.warning, c.surface),
          'on warning': (c.onWarning, c.warning),
          'danger on surface': (c.danger, c.surface),
          'on danger': (c.onDanger, c.danger),
        };
        expect(contrast(c.border, c.canvas), greaterThanOrEqualTo(3));
        expect(contrast(c.border, c.surface), greaterThanOrEqualTo(3));
        expect(contrast(c.border, c.surfaceRaised), greaterThanOrEqualTo(3));
        for (final e in pairs.entries) {
          expect(
            contrast(e.value.$1, e.value.$2),
            greaterThanOrEqualTo(4.5),
            reason: e.key,
          );
        }
      });

      test('member colours read on $brightness surfaces and avatars', () {
        final c = YapColors.of(brightness);
        expect(c.members, hasLength(10));
        for (var i = 0; i < c.members.length; i++) {
          final m = c.members[i];
          expect(
            contrast(m, c.bubbleTheirs),
            greaterThanOrEqualTo(4.5),
            reason: 'member $i on their bubble',
          );
          expect(
            contrast(m, c.surface),
            greaterThanOrEqualTo(4.5),
            reason: 'member $i on surface',
          );
          expect(
            contrast(m, c.canvas),
            greaterThanOrEqualTo(4.5),
            reason: 'member $i on canvas',
          );
          expect(
            contrast(onColorFor(m), m),
            greaterThanOrEqualTo(4.5),
            reason: 'initial on member $i',
          );
        }
      });
    }

    test('the two brightnesses have distinct member palettes', () {
      expect(
        YapColors.light.members.first,
        isNot(YapColors.dark.members.first),
      );
    });
  });

  group('deterministic member colour', () {
    test('FNV-1a matches the reference values', () {
      expect(fnv1a32(''), 2166136261);
      expect(fnv1a32('alex'), 3852794181);
      expect(fnv1a32('bob'), 2261164244);
      expect(fnv1a32('e2e_alice'), 2104214834);
      expect(fnv1a32('Ünïcode'), 3119013579);
    });

    test('same name gives the same colour, index in range', () {
      expect(memberIndexFor('alex'), 1);
      expect(memberIndexFor('bob'), 4);
      expect(memberIndexFor('e2e_alice'), 4);
      expect(memberIndexFor('Ünïcode'), 9);
      for (final name in ['x', 'y', 'someone', 'group member 10']) {
        final i = memberIndexFor(name);
        expect(i, inInclusiveRange(0, 9));
        expect(memberIndexFor(name), i);
      }
      expect(
        memberColorFor(YapColors.light, 'alex'),
        YapColors.light.members[1],
      );
    });

    test('initials', () {
      expect(YapAvatar.initialFor('alex'), 'A');
      expect(YapAvatar.initialFor('  bob'), 'B');
      expect(YapAvatar.initialFor(''), '?');
    });

    testWidgets('avatar renders the initial and a semantics label', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: yapTheme(Brightness.light),
          home: const Scaffold(
            body: Center(child: YapAvatar(name: 'alex')),
          ),
        ),
      );
      expect(find.text('A'), findsOneWidget);
      expect(tester.getSemantics(find.byType(YapAvatar)).label, 'alex');
    });
  });

  group('breakpoints', () {
    test('ScreenClass.fromWidth', () {
      expect(ScreenClass.fromWidth(360), ScreenClass.compact);
      expect(ScreenClass.fromWidth(599.9), ScreenClass.compact);
      expect(ScreenClass.fromWidth(600), ScreenClass.medium);
      expect(ScreenClass.fromWidth(839), ScreenClass.medium);
      expect(ScreenClass.fromWidth(840), ScreenClass.expanded);
      expect(ScreenClass.fromWidth(1600), ScreenClass.expanded);
    });

    testWidgets(
      'Adaptive picks by width and falls back to the next smaller class',
      (tester) async {
        Future<String> pump(
          double width, {
          bool withMedium = false,
          bool withExpanded = true,
        }) async {
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(size: Size(width, 800)),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Adaptive(
                  compact: (_) => const Text('compact'),
                  medium: withMedium ? (_) => const Text('medium') : null,
                  expanded: withExpanded ? (_) => const Text('expanded') : null,
                ),
              ),
            ),
          );
          return (tester.widget<Text>(find.byType(Text)).data)!;
        }

        expect(await pump(400), 'compact');
        expect(await pump(700, withMedium: true), 'medium');
        expect(await pump(700), 'compact');
        expect(await pump(1000), 'expanded');
        expect(
          await pump(1000, withExpanded: false, withMedium: true),
          'medium',
        );
        expect(await pump(1000, withExpanded: false), 'compact');
      },
    );
  });

  testWidgets('reduced motion turns durations into zero', (tester) async {
    late Duration normal;
    late Duration reduced;
    await tester.pumpWidget(
      Builder(
        builder: (context) {
          normal = YapMotion.duration(context, YapMotion.medium);
          return const SizedBox();
        },
      ),
    );
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Builder(
          builder: (context) {
            reduced = YapMotion.duration(context, YapMotion.medium);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(normal, YapMotion.medium);
    expect(reduced, Duration.zero);
  });
}
