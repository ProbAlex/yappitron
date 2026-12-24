import 'package:material_ui/material_ui.dart';

/// The accent-dependent colours of one palette in one brightness. Neutrals (canvas, surfaces,
/// text) are shared by every palette of a brightness; see [YapColors.build].
@immutable
class YapAccentSet {
  const YapAccentSet({
    required this.accent,
    required this.onAccent,
    required this.accentSoft,
    required this.onAccentSoft,
    required this.bubbleStart,
    required this.bubbleEnd,
    required this.onBubble,
    required this.glow,
  });

  /// Text, links, primary buttons, focus. At least 4.5:1 on surface and canvas.
  final Color accent;
  final Color onAccent;
  final Color accentSoft;
  final Color onAccentSoft;

  /// Own bubbles run from [bubbleStart] (top left) to [bubbleEnd] (bottom right). White text
  /// ([onBubble]) meets 4.5:1 at both ends.
  final Color bubbleStart;
  final Color bubbleEnd;
  final Color onBubble;

  /// The luminous colour of live things (typing glow, speaking ring, send button). Decorative,
  /// so it needs 3:1 against the canvas, not text contrast.
  final Color glow;
}

/// One of the six accent palettes. Chosen in Settings, Appearance, stored as [id] in
/// `AppSettings.accent`.
@immutable
class YapPalette {
  const YapPalette({
    required this.id,
    required this.name,
    required this.light,
    required this.dark,
  });

  final String id;
  final String name;
  final YapAccentSet light;
  final YapAccentSet dark;

  YapAccentSet of(Brightness b) => b == Brightness.dark ? dark : light;
}

/// The default palette. Unknown ids fall back to it, see [paletteFor].
const String yapDefaultPalette = 'tidepool';

/// The six palettes, in the order Settings shows them. Every pair of values here is checked by
/// test/theme_test.dart and written up in docs/DESIGN_SYSTEM.md.
const List<YapPalette> yapPalettes = [
  YapPalette(
    id: 'tidepool',
    name: 'Tidepool',
    light: YapAccentSet(
      accent: Color(0xFF0B6B68),
      onAccent: Color(0xFFFFFFFF),
      accentSoft: Color(0xFFCDEFEA),
      onAccentSoft: Color(0xFF053B38),
      bubbleStart: Color(0xFF0B5F66),
      bubbleEnd: Color(0xFF1E4D7E),
      onBubble: Color(0xFFFFFFFF),
      glow: Color(0xFF13877F),
    ),
    dark: YapAccentSet(
      accent: Color(0xFF63D3C6),
      onAccent: Color(0xFF00302B),
      accentSoft: Color(0xFF0E4A47),
      onAccentSoft: Color(0xFFC5F2EC),
      bubbleStart: Color(0xFF137079),
      bubbleEnd: Color(0xFF22478A),
      onBubble: Color(0xFFF2FBF9),
      glow: Color(0xFF5EE6D6),
    ),
  ),
  YapPalette(
    id: 'dusk',
    name: 'Dusk',
    light: YapAccentSet(
      accent: Color(0xFF4A3FB0),
      onAccent: Color(0xFFFFFFFF),
      accentSoft: Color(0xFFE3E0FA),
      onAccentSoft: Color(0xFF241D66),
      bubbleStart: Color(0xFF3B3AA0),
      bubbleEnd: Color(0xFF5A36A0),
      onBubble: Color(0xFFFFFFFF),
      glow: Color(0xFF7A6CE0),
    ),
    dark: YapAccentSet(
      accent: Color(0xFFA9A6FF),
      onAccent: Color(0xFF1B1550),
      accentSoft: Color(0xFF2F2A6E),
      onAccentSoft: Color(0xFFE4E2FF),
      bubbleStart: Color(0xFF3A3A8C),
      bubbleEnd: Color(0xFF553A8C),
      onBubble: Color(0xFFF7F6FF),
      glow: Color(0xFF9C98FF),
    ),
  ),
  YapPalette(
    id: 'citrus',
    name: 'Citrus',
    light: YapAccentSet(
      accent: Color(0xFFA23E1F),
      onAccent: Color(0xFFFFFFFF),
      accentSoft: Color(0xFFFBE3D6),
      onAccentSoft: Color(0xFF4A1A0A),
      bubbleStart: Color(0xFFA8412A),
      bubbleEnd: Color(0xFF8A5A00),
      onBubble: Color(0xFFFFFFFF),
      glow: Color(0xFFB8641A),
    ),
    dark: YapAccentSet(
      accent: Color(0xFFFFB38A),
      onAccent: Color(0xFF3D1A0B),
      accentSoft: Color(0xFF5C2A18),
      onAccentSoft: Color(0xFFFFE2D2),
      bubbleStart: Color(0xFF8E3A22),
      bubbleEnd: Color(0xFF74500C),
      onBubble: Color(0xFFFFF8F0),
      glow: Color(0xFFFFB84D),
    ),
  ),
  YapPalette(
    id: 'rose',
    name: 'Rose',
    light: YapAccentSet(
      accent: Color(0xFFA3224A),
      onAccent: Color(0xFFFFFFFF),
      accentSoft: Color(0xFFFBDDE6),
      onAccentSoft: Color(0xFF4A0E24),
      bubbleStart: Color(0xFFA8284F),
      bubbleEnd: Color(0xFF9A2D5E),
      onBubble: Color(0xFFFFFFFF),
      glow: Color(0xFFD9557F),
    ),
    dark: YapAccentSet(
      accent: Color(0xFFFF9DB4),
      onAccent: Color(0xFF3F0A1C),
      accentSoft: Color(0xFF5A1A30),
      onAccentSoft: Color(0xFFFFDCE6),
      bubbleStart: Color(0xFF7E1F3D),
      bubbleEnd: Color(0xFF8A2350),
      onBubble: Color(0xFFFFF7F9),
      glow: Color(0xFFFF8FAB),
    ),
  ),
  YapPalette(
    id: 'forest',
    name: 'Forest',
    light: YapAccentSet(
      accent: Color(0xFF1E6B38),
      onAccent: Color(0xFFFFFFFF),
      accentSoft: Color(0xFFD5EFDC),
      onAccentSoft: Color(0xFF0B3317),
      bubbleStart: Color(0xFF1F6B3A),
      bubbleEnd: Color(0xFF1B5E5A),
      onBubble: Color(0xFFFFFFFF),
      glow: Color(0xFF1F8A4E),
    ),
    dark: YapAccentSet(
      accent: Color(0xFF7FD9A0),
      onAccent: Color(0xFF00301A),
      accentSoft: Color(0xFF17432A),
      onAccentSoft: Color(0xFFCDF5DB),
      bubbleStart: Color(0xFF1D5A34),
      bubbleEnd: Color(0xFF1B4F55),
      onBubble: Color(0xFFF2FBF5),
      glow: Color(0xFF6EE8A0),
    ),
  ),
  YapPalette(
    id: 'graphite',
    name: 'Graphite',
    light: YapAccentSet(
      accent: Color(0xFF3A4550),
      onAccent: Color(0xFFFFFFFF),
      accentSoft: Color(0xFFE4E8EC),
      onAccentSoft: Color(0xFF151B21),
      bubbleStart: Color(0xFF3A4550),
      bubbleEnd: Color(0xFF2A323B),
      onBubble: Color(0xFFFFFFFF),
      glow: Color(0xFF6F8294),
    ),
    dark: YapAccentSet(
      accent: Color(0xFFC9D3DC),
      onAccent: Color(0xFF111820),
      accentSoft: Color(0xFF2A3440),
      onAccentSoft: Color(0xFFE6ECF2),
      bubbleStart: Color(0xFF3A4652),
      bubbleEnd: Color(0xFF2B3440),
      onBubble: Color(0xFFF5F8FA),
      glow: Color(0xFFB9C6D3),
    ),
  ),
];

/// The palette for [id], or tidepool when the id is unknown.
YapPalette paletteFor(String? id) {
  for (final p in yapPalettes) {
    if (p.id == id) return p;
  }
  return yapPalettes.first;
}
