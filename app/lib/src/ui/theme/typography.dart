import 'package:material_ui/material_ui.dart';

/// Type scale. The app uses the platform's default sans-serif face (no web font downloads,
/// nothing fetched at runtime). Character comes from weight, tracking and line height.
///
/// Scale (logical px): 12 / 14 / 15 / 16 / 18 / 20 / 24 / 28. Body never goes below 14.
TextTheme yapTextTheme({required Color text, required Color muted}) {
  TextStyle s(
    double size,
    FontWeight w,
    double height,
    double tracking,
    Color c,
  ) => TextStyle(
    fontSize: size,
    fontWeight: w,
    height: height,
    letterSpacing: tracking,
    color: c,
  );

  return TextTheme(
    displaySmall: s(28, FontWeight.w600, 1.2, -0.4, text),
    headlineMedium: s(24, FontWeight.w600, 1.25, -0.3, text),
    headlineSmall: s(20, FontWeight.w600, 1.3, -0.2, text),
    titleLarge: s(18, FontWeight.w600, 1.3, -0.1, text),
    titleMedium: s(16, FontWeight.w600, 1.35, 0, text),
    titleSmall: s(14, FontWeight.w600, 1.35, 0.1, text),
    bodyLarge: s(16, FontWeight.w400, 1.5, 0, text),
    bodyMedium: s(15, FontWeight.w400, 1.5, 0, text),
    bodySmall: s(14, FontWeight.w400, 1.45, 0, muted),
    labelLarge: s(15, FontWeight.w600, 1.3, 0.1, text),
    labelMedium: s(14, FontWeight.w500, 1.3, 0.1, muted),
    labelSmall: s(12, FontWeight.w500, 1.3, 0.2, muted),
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
