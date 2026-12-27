import 'dart:convert';

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import 'palettes.dart';

export 'palettes.dart';

/// Colour tokens for Yappitron. Every text pair in both brightnesses and every palette meets WCAG AA
/// (4.5:1); see docs/DESIGN_SYSTEM.md and test/theme_test.dart.
///
/// Read them with `Theme.of(context).extension<YapColors>()!` or `context.yap` (see theme.dart).
/// Neutrals are shared by every palette of a brightness. The palette only sets the accent family.
@immutable
class YapColors extends ThemeExtension<YapColors> {
  const YapColors({
    required this.brightness,
    required this.paletteId,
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
    required this.bubbleMineEnd,
    required this.onBubbleMine,
    required this.bubbleTheirs,
    required this.onBubbleTheirs,
    required this.glow,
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

  /// The id of the accent palette these colours come from (see [yapPalettes]).
  final String paletteId;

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

  /// Own bubbles run as a gradient from [bubbleMine] to [bubbleMineEnd]. Other bubbles are flat.
  final Color bubbleMine;
  final Color bubbleMineEnd;
  final Color onBubbleMine;
  final Color bubbleTheirs;
  final Color onBubbleTheirs;

  /// The glow of live things (typing preview, speaking ring, recording, send button with content).
  /// Decorative; never used for text.
  final Color glow;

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

  /// The gradient of your own bubbles and of the send button.
  LinearGradient get bubbleGradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [bubbleMine, bubbleMineEnd],
  );

  static const _lightNeutrals = _Neutrals(
    brightness: Brightness.light,
    canvas: Color(0xFFF7F6F2),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFECEAE2),
    border: Color(0xFF7D8580),
    divider: Color(0xFFE3E0D8),
    text: Color(0xFF123330),
    textMuted: Color(0xFF55655F),
    bubbleTheirs: Color(0xFFFFFFFF),
    onBubbleTheirs: Color(0xFF123330),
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

  // Dark ink is blue-black, never pure black. Each higher layer is a little lighter.
  static const _darkNeutrals = _Neutrals(
    brightness: Brightness.dark,
    canvas: Color(0xFF0B1016),
    surface: Color(0xFF121922),
    surfaceRaised: Color(0xFF1B2430),
    border: Color(0xFF6A798C),
    divider: Color(0xFF222D3A),
    text: Color(0xFFE6EDF3),
    textMuted: Color(0xFF9BA9B8),
    bubbleTheirs: Color(0xFF1B2430),
    onBubbleTheirs: Color(0xFFE6EDF3),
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

  /// The colours of [paletteId] in [brightness]. Unknown ids use tidepool.
  static YapColors build(Brightness brightness, [String? paletteId]) {
    final palette = paletteFor(paletteId);
    final n = brightness == Brightness.dark ? _darkNeutrals : _lightNeutrals;
    final a = palette.of(brightness);
    return YapColors(
      brightness: brightness,
      paletteId: palette.id,
      canvas: n.canvas,
      surface: n.surface,
      surfaceRaised: n.surfaceRaised,
      border: n.border,
      divider: n.divider,
      text: n.text,
      textMuted: n.textMuted,
      accent: a.accent,
      onAccent: a.onAccent,
      accentSoft: a.accentSoft,
      onAccentSoft: a.onAccentSoft,
      bubbleMine: a.bubbleStart,
      bubbleMineEnd: a.bubbleEnd,
      onBubbleMine: a.onBubble,
      bubbleTheirs: n.bubbleTheirs,
      onBubbleTheirs: n.onBubbleTheirs,
      glow: a.glow,
      success: n.success,
      onSuccess: n.onSuccess,
      warning: n.warning,
      onWarning: n.onWarning,
      danger: n.danger,
      onDanger: n.onDanger,
      scrim: n.scrim,
      members: n.members,
    );
  }

  /// The default palette (tidepool) for [b]. Cached, so `identical` holds for the same brightness.
  static final YapColors light = build(Brightness.light);
  static final YapColors dark = build(Brightness.dark);

  static YapColors of(Brightness b) => b == Brightness.dark ? dark : light;

  /// Two colour sets are equal when they are the same brightness and palette. Built sets are
  /// pure functions of those two values.
  @override
  bool operator ==(Object other) =>
      other is YapColors &&
      other.brightness == brightness &&
      other.paletteId == paletteId;

  @override
  int get hashCode => Object.hash(brightness, paletteId);

  @override
  YapColors copyWith({
    Brightness? brightness,
    String? paletteId,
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
    Color? bubbleMineEnd,
    Color? onBubbleMine,
    Color? bubbleTheirs,
    Color? onBubbleTheirs,
    Color? glow,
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
    paletteId: paletteId ?? this.paletteId,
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
    bubbleMineEnd: bubbleMineEnd ?? this.bubbleMineEnd,
    onBubbleMine: onBubbleMine ?? this.onBubbleMine,
    bubbleTheirs: bubbleTheirs ?? this.bubbleTheirs,
    onBubbleTheirs: onBubbleTheirs ?? this.onBubbleTheirs,
    glow: glow ?? this.glow,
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
      paletteId: t < 0.5 ? paletteId : other.paletteId,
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
      bubbleMineEnd: l(bubbleMineEnd, other.bubbleMineEnd),
      onBubbleMine: l(onBubbleMine, other.onBubbleMine),
      bubbleTheirs: l(bubbleTheirs, other.bubbleTheirs),
      onBubbleTheirs: l(onBubbleTheirs, other.onBubbleTheirs),
      glow: l(glow, other.glow),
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

/// Neutral values for one brightness. Private: palettes only change the accent.
@immutable
class _Neutrals {
  const _Neutrals({
    required this.brightness,
    required this.canvas,
    required this.surface,
    required this.surfaceRaised,
    required this.border,
    required this.divider,
    required this.text,
    required this.textMuted,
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
  final Color canvas;
  final Color surface;
  final Color surfaceRaised;
  final Color border;
  final Color divider;
  final Color text;
  final Color textMuted;
  final Color bubbleTheirs;
  final Color onBubbleTheirs;
  final Color success;
  final Color onSuccess;
  final Color warning;
  final Color onWarning;
  final Color danger;
  final Color onDanger;
  final Color scrim;
  final List<Color> members;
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

/// Motion tokens. Motion has a job: it confirms a tap, carries a new bubble in, or shows that
/// something is live. Every animation goes through [duration] or [spring], which return zero or
/// no motion when the platform asks for reduced motion.
abstract final class YapMotion {
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration medium = Duration(milliseconds: 200);
  static const Duration slow = Duration(milliseconds: 320);

  /// A letter easing in on a ghost bubble, per new character.
  static const Duration letter = Duration(milliseconds: 180);

  /// Half a cycle of a live glow or the caret. Loops run only for live things.
  static const Duration breath = Duration(milliseconds: 1600);

  /// One lap of a shimmer placeholder.
  static const Duration shimmer = Duration(milliseconds: 1400);

  static const Curve enter = Cubic(0.23, 1.0, 0.32, 1.0);
  static const Curve exit = Curves.easeInCubic;
  static const Curve standard = Curves.easeInOutCubic;

  /// Used by [spring]: a little give, no visible overshoot on small moves.
  static final SpringDescription springSoft =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 420, ratio: 0.86);

  /// Used for sheets and new bubbles. Slightly livelier than [springSoft].
  static final SpringDescription springLively =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 340, ratio: 0.78);

  /// Whether motion is reduced for [context] (the app's reduce-motion setting or the platform's).
  static bool reduced(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  /// [d], or [Duration.zero] when the platform asks to reduce motion.
  static Duration duration(BuildContext context, Duration d) =>
      reduced(context) ? Duration.zero : d;

  /// Moves [controller] to [target] with a spring, or jumps there when motion is reduced.
  /// Returns the future of the spring, or a completed future when it jumped.
  static Future<void> spring(
    BuildContext context,
    AnimationController controller,
    double target, {
    SpringDescription? description,
  }) {
    if (reduced(context)) {
      controller.value = target;
      return Future.value();
    }
    return controller.animateWith(
      SpringSimulation(
        description ?? springSoft,
        controller.value,
        target,
        controller.velocity,
      ),
    );
  }
}

/// Elevation and shadows. Surfaces are flat by default; menus, sheets and floating buttons lift
/// with one soft, layered shadow.
abstract final class YapElevation {
  static const double flat = 0;
  static const double raised = 1;
  static const double overlay = 3;

  /// Soft layered shadow for menus, sheets and the floating send button. Lighter in dark mode.
  static List<BoxShadow> layered(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    return [
      BoxShadow(
        color: (dark ? const Color(0xFF000000) : const Color(0xFF0B1016))
            .withValues(alpha: dark ? 0.45 : 0.10),
        blurRadius: 28,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      ),
      BoxShadow(
        color: (dark ? const Color(0xFF000000) : const Color(0xFF0B1016))
            .withValues(alpha: dark ? 0.30 : 0.05),
        blurRadius: 3,
        offset: const Offset(0, 1),
      ),
    ];
  }
}
