import 'package:material_ui/material_ui.dart';

import 'spacing.dart';
import 'tokens.dart';
import 'typography.dart';

export 'breakpoints.dart';
export 'spacing.dart';
export 'tokens.dart';
export 'typography.dart';

/// The app theme for [brightness]. Components read colours from [YapColors] (`context.yap`),
/// not from raw hex values.
ThemeData yapTheme(Brightness brightness) {
  final c = YapColors.of(brightness);
  final isDark = brightness == Brightness.dark;
  final inverseSurface = isDark
      ? const Color(0xFFE6EBE9)
      : const Color(0xFF1B1F1E);
  final onInverse = isDark ? const Color(0xFF121514) : const Color(0xFFF7F6F2);

  final scheme = ColorScheme(
    brightness: brightness,
    primary: c.accent,
    onPrimary: c.onAccent,
    primaryContainer: c.accentSoft,
    onPrimaryContainer: c.onAccentSoft,
    secondary: c.textMuted,
    onSecondary: c.surface,
    secondaryContainer: c.surfaceRaised,
    onSecondaryContainer: c.text,
    error: c.danger,
    onError: c.onDanger,
    surface: c.surface,
    onSurface: c.text,
    onSurfaceVariant: c.textMuted,
    surfaceContainerLowest: c.canvas,
    surfaceContainerLow: c.surface,
    surfaceContainer: c.surfaceRaised,
    surfaceContainerHigh: c.surfaceRaised,
    surfaceContainerHighest: c.surfaceRaised,
    outline: c.textMuted,
    outlineVariant: c.border,
    scrim: c.scrim,
    inverseSurface: inverseSurface,
    onInverseSurface: onInverse,
    inversePrimary: c.accent,
    surfaceTint: Colors.transparent,
  );

  final text = yapTextTheme(text: c.text, muted: c.textMuted);
  final shapeSm = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(YapRadius.sm),
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    extensions: [c],
    scaffoldBackgroundColor: c.canvas,
    canvasColor: c.surface,
    dividerColor: c.divider,
    focusColor: c.accent.withAlpha(0x29),
    textTheme: text,
    primaryTextTheme: text,
    appBarTheme: AppBarThemeData(
      backgroundColor: c.canvas,
      foregroundColor: c.text,
      surfaceTintColor: Colors.transparent,
      elevation: YapElevation.flat,
      scrolledUnderElevation: YapElevation.flat,
      centerTitle: false,
      titleTextStyle: text.titleLarge,
    ),
    cardTheme: CardThemeData(
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: YapElevation.flat,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: YapRadius.cardRadius,
        side: BorderSide(color: c.divider),
      ),
    ),
    listTileTheme: ListTileThemeData(
      minTileHeight: YapSpace.tapTarget + 8,
      contentPadding: const EdgeInsets.symmetric(horizontal: YapSpace.lg),
      iconColor: c.textMuted,
      titleTextStyle: text.bodyLarge,
      subtitleTextStyle: text.bodySmall,
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: c.surfaceRaised,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: YapSpace.lg,
        vertical: YapSpace.md,
      ),
      labelStyle: text.bodyMedium?.copyWith(color: c.textMuted),
      helperStyle: text.bodySmall,
      errorStyle: text.bodySmall?.copyWith(color: c.danger),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(YapRadius.sm),
        borderSide: BorderSide(color: c.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(YapRadius.sm),
        borderSide: BorderSide(color: c.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(YapRadius.sm),
        borderSide: BorderSide(color: c.accent, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(YapRadius.sm),
        borderSide: BorderSide(color: c.danger),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(YapSpace.tapTarget, YapSpace.tapTarget),
        padding: const EdgeInsets.symmetric(horizontal: YapSpace.xl),
        shape: shapeSm,
        backgroundColor: c.accent,
        foregroundColor: c.onAccent,
        textStyle: text.labelLarge,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: inverseSurface,
      contentTextStyle: text.bodyMedium?.copyWith(color: onInverse),
      shape: shapeSm,
      elevation: YapElevation.overlay,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: YapElevation.overlay,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(YapRadius.lg),
      ),
      titleTextStyle: text.headlineSmall,
      contentTextStyle: text.bodyMedium,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      modalBackgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: YapElevation.overlay,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(borderRadius: YapRadius.sheetRadius),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.onAccent : c.textMuted,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.accent : c.surfaceRaised,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.transparent : c.border,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: c.accentSoft,
      height: 72,
      labelTextStyle: WidgetStatePropertyAll(text.labelSmall),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: c.surface,
      indicatorColor: c.accentSoft,
      minWidth: 80,
      selectedIconTheme: IconThemeData(color: c.onAccentSoft),
      unselectedIconTheme: IconThemeData(color: c.textMuted),
      selectedLabelTextStyle: text.labelMedium?.copyWith(color: c.text),
      unselectedLabelTextStyle: text.labelMedium,
    ),
    dividerTheme: DividerThemeData(color: c.divider, thickness: 1, space: 1),
    chipTheme: ChipThemeData(
      brightness: brightness,
      backgroundColor: c.surfaceRaised,
      selectedColor: c.accentSoft,
      disabledColor: c.surfaceRaised,
      labelStyle: text.labelMedium?.copyWith(color: c.text),
      secondaryLabelStyle: text.labelMedium?.copyWith(color: c.onAccentSoft),
      side: BorderSide(color: c.border),
      shape: const StadiumBorder(),
      padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm),
    ),
  );
}

extension YapThemeContext on BuildContext {
  /// The colour tokens of the current theme.
  YapColors get yap => Theme.of(this).extension<YapColors>()!;
}
