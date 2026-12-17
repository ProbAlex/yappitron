import 'dart:convert';

import 'package:material_ui/material_ui.dart';

/// Colour tokens for Yappitron. Every text pair in both brightnesses meets WCAG AA (4.5:1);
/// see docs/DESIGN_SYSTEM.md and test/theme_test.dart.
///
/// Read them with `Theme.of(context).extension<YapColors>()!` or `context.yap` (see theme.dart).
@immutable
class YapColors extends ThemeExtension<YapColors> {
  const YapColors({
    required this.brightness,
    required this.canvas,
    required this.surface,
    required this.surfaceRaised,
    required this.border,
    required this.divider,
    required this.text,
    required this.textMuted,
    required this.accent,
    required this.onAccent,
    required this.accentSoft,
    required this.onAccentSoft,
    required this.bubbleMine,
    required this.onBubbleMine,
    required this.bubbleTheirs,
    required this.onBubbleTheirs,
    required this.success,
    required this.onSuccess,
    required this.warning,
    required this.onWarning,
    required this.danger,
    required this.onDanger,
    required this.scrim,
    required this.members,
  });

  final Brightness brightness;

  // Surfaces. canvas is the page ground; surface holds cards and sheets; surfaceRaised holds
  // bubbles from others, chips and input fills.
  final Color canvas;
  final Color surface;
  final Color surfaceRaised;

  /// Control boundaries: input outlines, switch tracks. At least 3:1 against surface and canvas
  /// (WCAG 1.4.11), so a field is visible without its text.
  final Color border;

  /// Decorative hairlines: card outlines, list dividers. Not used to identify controls.
  final Color divider;

  final Color text;
  final Color textMuted;

  /// The one brand accent: primary buttons, links, focus, own unread counts.
  final Color accent;
  final Color onAccent;
  final Color accentSoft;
  final Color onAccentSoft;

  /// Bubbles. Mine is the accent; theirs sits on the raised surface.
  final Color bubbleMine;
  final Color onBubbleMine;
  final Color bubbleTheirs;
  final Color onBubbleTheirs;

  final Color success;
  final Color onSuccess;
  final Color warning;
  final Color onWarning;
  final Color danger;
  final Color onDanger;

  /// Modal barrier colour (dialogs, sheets). Not text.
  final Color scrim;

  /// Ten colours for group senders and their avatars, tuned for this brightness.
  /// Index with [memberColorFor].
  final List<Color> members;

  static const YapColors light = YapColors(
    brightness: Brightness.light,
    canvas: Color(0xFFF7F6F2),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFEFEDE6),
    border: Color(0xFF7D8580),
    divider: Color(0xFFE3E0D8),
    text: Color(0xFF1B1F1E),
    textMuted: Color(0xFF5B635F),
    accent: Color(0xFF0E6B63),
    onAccent: Color(0xFFFFFFFF),
    accentSoft: Color(0xFFCFEDE7),
    onAccentSoft: Color(0xFF05302B),
    bubbleMine: Color(0xFF0E6B63),
    onBubbleMine: Color(0xFFFFFFFF),
    bubbleTheirs: Color(0xFFEFEDE6),
    onBubbleTheirs: Color(0xFF1B1F1E),
    success: Color(0xFF1F7A3D),
    onSuccess: Color(0xFFFFFFFF),
    warning: Color(0xFF8A5A00),
    onWarning: Color(0xFFFFFFFF),
    danger: Color(0xFFB42318),
    onDanger: Color(0xFFFFFFFF),
    scrim: Color(0x66000000),
    members: [
      Color(0xFF9A3412), // rust
      Color(0xFF855A00), // ochre
      Color(0xFF4D6B12), // olive
      Color(0xFF1E7A3C), // green
      Color(0xFF00717F), // teal
      Color(0xFF1D4ED8), // blue
      Color(0xFF4338CA), // indigo
      Color(0xFF7E22CE), // violet
      Color(0xFFA21CAF), // plum
      Color(0xFFBE123C), // rose
    ],
  );

  static const YapColors dark = YapColors(
    brightness: Brightness.dark,
    canvas: Color(0xFF121514),
    surface: Color(0xFF1A1E1D),
    surfaceRaised: Color(0xFF262D2B),
    border: Color(0xFF6F7A76),
    divider: Color(0xFF2C3431),
    text: Color(0xFFE6EBE9),
    textMuted: Color(0xFFA3ADA9),
    accent: Color(0xFF5FD0BF),
    onAccent: Color(0xFF00302A),
    accentSoft: Color(0xFF0F4A43),
    onAccentSoft: Color(0xFFC9F2EA),
    bubbleMine: Color(0xFF1D5F58),
    onBubbleMine: Color(0xFFF2FBF9),
    bubbleTheirs: Color(0xFF262D2B),
    onBubbleTheirs: Color(0xFFE6EBE9),
    success: Color(0xFF7BD69A),
    onSuccess: Color(0xFF0B2414),
    warning: Color(0xFFF5C36B),
    onWarning: Color(0xFF2A1D00),
    danger: Color(0xFFFF8A80),
    onDanger: Color(0xFF3A0A06),
    scrim: Color(0x99000000),
    members: [
      Color(0xFFFDA772), // apricot
      Color(0xFFE8C25A), // butter
      Color(0xFFA6D36E), // lime
      Color(0xFF6FD08C), // mint
      Color(0xFF5ED3E4), // sky
      Color(0xFF7DB4FF), // cornflower
      Color(0xFFA9A6FF), // periwinkle
      Color(0xFFCFA2FF), // lilac
      Color(0xFFF28BD8), // orchid
      Color(0xFFFF94A6), // coral
    ],
  );

  static YapColors of(Brightness b) => b == Brightness.dark ? dark : light;

  @override
  YapColors copyWith({
    Brightness? brightness,
    Color? canvas,
    Color? surface,
    Color? surfaceRaised,
    Color? border,
    Color? divider,
    Color? text,
    Color? textMuted,
    Color? accent,
    Color? onAccent,
    Color? accentSoft,
    Color? onAccentSoft,
    Color? bubbleMine,
    Color? onBubbleMine,
    Color? bubbleTheirs,
    Color? onBubbleTheirs,
    Color? success,
    Color? onSuccess,
    Color? warning,
    Color? onWarning,
    Color? danger,
    Color? onDanger,
    Color? scrim,
    List<Color>? members,
  }) => YapColors(
    brightness: brightness ?? this.brightness,
    canvas: canvas ?? this.canvas,
    surface: surface ?? this.surface,
    surfaceRaised: surfaceRaised ?? this.surfaceRaised,
    border: border ?? this.border,
    divider: divider ?? this.divider,
    text: text ?? this.text,
    textMuted: textMuted ?? this.textMuted,
    accent: accent ?? this.accent,
    onAccent: onAccent ?? this.onAccent,
    accentSoft: accentSoft ?? this.accentSoft,
    onAccentSoft: onAccentSoft ?? this.onAccentSoft,
    bubbleMine: bubbleMine ?? this.bubbleMine,
    onBubbleMine: onBubbleMine ?? this.onBubbleMine,
    bubbleTheirs: bubbleTheirs ?? this.bubbleTheirs,
    onBubbleTheirs: onBubbleTheirs ?? this.onBubbleTheirs,
    success: success ?? this.success,
    onSuccess: onSuccess ?? this.onSuccess,
    warning: warning ?? this.warning,
    onWarning: onWarning ?? this.onWarning,
    danger: danger ?? this.danger,
    onDanger: onDanger ?? this.onDanger,
    scrim: scrim ?? this.scrim,
    members: members ?? this.members,
  );

  @override
  YapColors lerp(ThemeExtension<YapColors>? other, double t) {
    if (other is! YapColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return YapColors(
      brightness: t < 0.5 ? brightness : other.brightness,
      canvas: l(canvas, other.canvas),
      surface: l(surface, other.surface),
      surfaceRaised: l(surfaceRaised, other.surfaceRaised),
      border: l(border, other.border),
      divider: l(divider, other.divider),
      text: l(text, other.text),
      textMuted: l(textMuted, other.textMuted),
      accent: l(accent, other.accent),
      onAccent: l(onAccent, other.onAccent),
      accentSoft: l(accentSoft, other.accentSoft),
      onAccentSoft: l(onAccentSoft, other.onAccentSoft),
      bubbleMine: l(bubbleMine, other.bubbleMine),
      onBubbleMine: l(onBubbleMine, other.onBubbleMine),
      bubbleTheirs: l(bubbleTheirs, other.bubbleTheirs),
      onBubbleTheirs: l(onBubbleTheirs, other.onBubbleTheirs),
      success: l(success, other.success),
      onSuccess: l(onSuccess, other.onSuccess),
      warning: l(warning, other.warning),
      onWarning: l(onWarning, other.onWarning),
      danger: l(danger, other.danger),
      onDanger: l(onDanger, other.onDanger),
      scrim: l(scrim, other.scrim),
      members: [
        for (var i = 0; i < members.length; i++)
          l(members[i], other.members[i]),
      ],
    );
  }
}

/// FNV-1a 32-bit hash over the UTF-8 bytes of [s].
///
/// Written so every intermediate value stays below 2^53, which keeps it exact on the web
/// (Dart's web ints are doubles). Same result on every platform; do not replace it with
/// `String.hashCode`, which is not stable across builds.
int fnv1a32(String s) {
  var h = 0x811c9dc5;
  for (final b in utf8.encode(s)) {
    h ^= b;
    final lo = h & 0xffff;
    final hi = (h >>> 16) & 0xffff;
    final low = lo * 0x0193;
    final mid = (hi * 0x0193 + lo * 0x0100) & 0xffff;
    h = ((mid << 16) + low) & 0xffffffff;
  }
  return h;
}

/// Index 0..9 into [YapColors.members] for a username or device name.
int memberIndexFor(String name) => fnv1a32(name) % 10;

/// The member colour for [name] in the given theme colours.
Color memberColorFor(YapColors colors, String name) =>
    colors.members[memberIndexFor(name)];

/// Black or white, whichever reads better on [background]. Used for avatar initials.
Color onColorFor(Color background) {
  final lum = background.computeLuminance();
  // Contrast with black is (L+0.05)/0.05, with white 1.05/(L+0.05); they cross at L ~ 0.179.
  return lum > 0.179 ? const Color(0xFF000000) : const Color(0xFFFFFFFF);
}

/// Motion tokens. Durations are short and the curves are standard, so motion stays calm.
/// Use [YapMotion.duration] everywhere so reduced-motion users get instant transitions.
abstract final class YapMotion {
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration medium = Duration(milliseconds: 200);
  static const Duration slow = Duration(milliseconds: 320);

  static const Curve enter = Curves.easeOutCubic;
  static const Curve exit = Curves.easeInCubic;
  static const Curve standard = Curves.easeInOutCubic;

  /// [d], or [Duration.zero] when the platform asks to reduce motion.
  static Duration duration(BuildContext context, Duration d) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : d;
}
