import 'package:material_ui/material_ui.dart';

/// The UI typeface: Figtree, bundled under assets/fonts (SIL Open Font License). Static instances
/// for 400, 500, 600 and 700 are registered in pubspec.yaml, so every weight is exact on every
/// platform. Other scripts fall back to the mirrored Noto fonts (scripts/fetch-web-fonts.sh).
const String yapFontFamily = 'Figtree';

/// Type scale. Logical px: 12 / 14 / 15 / 16 / 18 / 19 / 22 / 26 / 30. Body never goes below 14.
/// Titles are larger and tighter than the V2 scale, so headings look set rather than labelled.
TextTheme yapTextTheme({required Color text, required Color muted}) {
  TextStyle s(
    double size,
    FontWeight w,
    double height,
    double tracking,
    Color c,
  ) => TextStyle(
    fontFamily: yapFontFamily,
    fontSize: size,
    fontWeight: w,
    height: height,
    letterSpacing: tracking,
    color: c,
  );

  return TextTheme(
    displayLarge: s(34, FontWeight.w700, 1.1, -1.0, text),
    displayMedium: s(30, FontWeight.w700, 1.12, -0.8, text),
    displaySmall: s(26, FontWeight.w700, 1.15, -0.6, text),
    headlineMedium: s(24, FontWeight.w700, 1.2, -0.5, text),
    headlineSmall: s(22, FontWeight.w700, 1.22, -0.4, text),
    titleLarge: s(19, FontWeight.w600, 1.25, -0.3, text),
    titleMedium: s(16, FontWeight.w600, 1.3, -0.1, text),
    titleSmall: s(14, FontWeight.w600, 1.3, 0, text),
    bodyLarge: s(16, FontWeight.w400, 1.42, -0.1, text),
    bodyMedium: s(15, FontWeight.w400, 1.42, -0.05, text),
    bodySmall: s(14, FontWeight.w400, 1.4, 0, muted),
    labelLarge: s(15, FontWeight.w600, 1.2, 0, text),
    labelMedium: s(14, FontWeight.w500, 1.2, 0, muted),
    labelSmall: s(12, FontWeight.w500, 1.2, 0.2, muted),
  );
}

/// Monospace for recovery keys, link codes and device ids. Tabular digits keep columns aligned.
const TextStyle yapMonoStyle = TextStyle(
  fontFamily: 'monospace',
  fontSize: 15,
  fontWeight: FontWeight.w600,
  height: 1.5,
  letterSpacing: 0.5,
  fontFeatures: [FontFeature.tabularFigures()],
);
