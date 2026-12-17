// Contrast and palette tests. Every accent palette, in both brightnesses, must keep its text and
// its own-bubble text readable (WCAG 2.x, the ratio the design system documents). Runs with:
//   flutter test test/theme_palette_test.dart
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
  test('six palettes, ids as documented, tidepool first (the default)', () {
    expect(yapPalettes.map((p) => p.id).toList(), [
      'tidepool',
      'dusk',
      'citrus',
      'rose',
      'forest',
      'graphite',
    ]);
    expect(yapDefaultPalette, 'tidepool');
  });

  test('unknown or missing palette ids fall back to tidepool', () {
    expect(paletteFor('no-such-palette').id, 'tidepool');
    expect(paletteFor(null).id, 'tidepool');
    expect(paletteFor('').id, 'tidepool');
    expect(paletteFor('dusk').id, 'dusk');
    expect(YapColors.build(Brightness.dark, 'nope').paletteId, 'tidepool');
  });

  test('tidepool colours are the cached defaults, and equal by value', () {
    expect(YapColors.of(Brightness.light), YapColors.build(Brightness.light));
    expect(
      yapTheme(Brightness.dark).extension<YapColors>(),
      YapColors.of(Brightness.dark),
    );
    expect(
      YapColors.build(Brightness.light, 'dusk') == YapColors.light,
      isFalse,
    );
  });

  for (final palette in yapPalettes) {
    for (final brightness in Brightness.values) {
      group('${palette.id} in $brightness', () {
        final c = YapColors.build(brightness, palette.id);

        test('text and accent pairs reach 4.5:1 on every surface', () {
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
            'own bubble text, start': (c.onBubbleMine, c.bubbleMine),
            'own bubble text, end': (c.onBubbleMine, c.bubbleMineEnd),
            'their bubble text': (c.onBubbleTheirs, c.bubbleTheirs),
            'success on surface': (c.success, c.surface),
            'on success': (c.onSuccess, c.success),
            'warning on surface': (c.warning, c.surface),
            'on warning': (c.onWarning, c.warning),
            'danger on surface': (c.danger, c.surface),
            'on danger': (c.onDanger, c.danger),
          };
          for (final e in pairs.entries) {
            expect(
              contrast(e.value.$1, e.value.$2),
              greaterThanOrEqualTo(4.5),
              reason: e.key,
            );
          }
        });

        test('controls and decorative glow reach 3:1', () {
          expect(contrast(c.border, c.canvas), greaterThanOrEqualTo(3));
          expect(contrast(c.border, c.surface), greaterThanOrEqualTo(3));
          expect(contrast(c.border, c.surfaceRaised), greaterThanOrEqualTo(3));
          expect(contrast(c.glow, c.canvas), greaterThanOrEqualTo(3));
          expect(contrast(c.glow, c.surface), greaterThanOrEqualTo(3));
        });

        test('the bubble gradient is a gradient, not a flat tone', () {
          expect(c.bubbleGradient.colors, [c.bubbleMine, c.bubbleMineEnd]);
          expect(c.bubbleMine, isNot(c.bubbleMineEnd));
        });

        test('avatar initials read on both ends of every member gradient', () {
          for (var i = 0; i < c.members.length; i++) {
            final name = 'name-with-slot-$i';
            final (start, end) = YapAvatar.gradientFor(c, name);
            final fg = onGradientFor(start, end);
            expect(
              contrast(fg, start),
              greaterThanOrEqualTo(4.5),
              reason:
                  'member $i start ${start.toARGB32().toRadixString(16)} ${fg.toARGB32().toRadixString(16)}',
            );
            expect(
              contrast(fg, end),
              greaterThanOrEqualTo(4.5),
              reason: 'member $i end ${end.toARGB32().toRadixString(16)}',
            );
          }
          for (final m in c.members) {
            expect(
              contrast(m, c.surface),
              greaterThanOrEqualTo(4.5),
              reason: 'member ${m.toARGB32().toRadixString(16)} on surface',
            );
          }
        });

        test('a theme builds with the palette and its colours', () {
          final theme = yapTheme(brightness, accent: palette.id);
          expect(theme.extension<YapColors>()!.paletteId, palette.id);
          expect(theme.colorScheme.primary, c.accent);
          expect(theme.navigationBarTheme.indicatorColor, c.accentSoft);
        });
      });
    }
  }

  test('yapThemeFor caches one theme per brightness and palette', () {
    final a = yapThemeFor(Brightness.light, 'dusk');
    expect(identical(a, yapThemeFor(Brightness.light, 'dusk')), isTrue);
    expect(identical(a, yapThemeFor(Brightness.light, 'citrus')), isFalse);
    expect(
      yapThemeFor(Brightness.dark, 'nope').extension<YapColors>()!.paletteId,
      'tidepool',
    );
  });

  test('lerp keeps the palette and moves the colours between two themes', () {
    final a = YapColors.build(Brightness.light, 'tidepool');
    final b = YapColors.build(Brightness.light, 'forest');
    final mid = a.lerp(b, 0.5);
    expect(mid.bubbleMine, Color.lerp(a.bubbleMine, b.bubbleMine, 0.5));
    expect(mid.glow, Color.lerp(a.glow, b.glow, 0.5));
    expect(a.lerp(null, 0.5), a);
  });

  test('tidepool hex values (the documented defaults)', () {
    final light = YapColors.light;
    final dark = YapColors.dark;
    expect(light.accent, const Color(0xFF0B6B68));
    expect(light.bubbleMine, const Color(0xFF0B5F66));
    expect(light.bubbleMineEnd, const Color(0xFF1E4D7E));
    expect(dark.accent, const Color(0xFF63D3C6));
    expect(dark.bubbleMine, const Color(0xFF137079));
    expect(dark.bubbleMineEnd, const Color(0xFF22478A));
    expect(dark.canvas, const Color(0xFF0B1016));
    expect(light.canvas, const Color(0xFFF7F6F2));
  });

  test('the registered typeface is Figtree in every text style', () {
    final t = yapTheme(Brightness.light).textTheme;
    for (final style in [
      t.bodyLarge,
      t.titleLarge,
      t.labelSmall,
      t.displaySmall,
    ]) {
      expect(style?.fontFamily, 'Figtree');
    }
  });
}
