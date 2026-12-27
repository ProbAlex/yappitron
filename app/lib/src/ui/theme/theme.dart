import 'package:material_ui/material_ui.dart';

import 'spacing.dart';
import 'tokens.dart';
import 'typography.dart';

export 'breakpoints.dart';
export 'palettes.dart';
export 'spacing.dart';
export 'tokens.dart';
export 'typography.dart';

/// The app theme for [brightness] and accent palette [accent] (an id from [yapPalettes]; unknown
/// ids use tidepool). Components read colours from [YapColors] (`context.yap`), never from hex.
ThemeData yapTheme(Brightness brightness, {String? accent}) {
  final c = YapColors.build(brightness, accent);
  // Snackbars and tooltips invert the page: ink in light mode, off-white in dark mode.
  final inverseSurface = c.text;
  final onInverse = c.canvas;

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
  final shapeMd = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(YapRadius.md),
  );
  final pill = const StadiumBorder();
  final focusRing = c.accent.withAlpha(0x33);

  ButtonStyle filled(Color bg, Color fg) => FilledButton.styleFrom(
    minimumSize: const Size(YapSpace.tapTarget, YapSpace.tapTarget),
    padding: const EdgeInsets.symmetric(horizontal: YapSpace.xl),
    shape: pill,
    backgroundColor: bg,
    foregroundColor: fg,
    disabledBackgroundColor: c.surfaceRaised,
    disabledForegroundColor: c.textMuted,
    textStyle: text.labelLarge,
    elevation: YapElevation.flat,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    extensions: [c],
    fontFamily: yapFontFamily,
    scaffoldBackgroundColor: c.canvas,
    canvasColor: c.surface,
    dividerColor: c.divider,
    focusColor: focusRing,
    hoverColor: c.accent.withAlpha(0x14),
    highlightColor: c.accent.withAlpha(0x1F),
    textTheme: text,
    primaryTextTheme: text,
    appBarTheme: AppBarThemeData(
      backgroundColor: c.canvas,
      foregroundColor: c.text,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: YapElevation.flat,
      scrolledUnderElevation: YapElevation.flat,
      centerTitle: false,
      titleSpacing: YapSpace.lg,
      toolbarHeight: 60,
      titleTextStyle: text.titleLarge,
      iconTheme: IconThemeData(color: c.text, size: 24),
    ),
    cardTheme: CardThemeData(
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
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
      hintStyle: text.bodyMedium?.copyWith(color: c.textMuted),
      helperStyle: text.bodySmall,
      errorStyle: text.bodySmall?.copyWith(color: c.danger),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(YapRadius.md),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(YapRadius.md),
        borderSide: BorderSide(color: c.border.withAlpha(0x66)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(YapRadius.md),
        borderSide: BorderSide(color: c.accent, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(YapRadius.md),
        borderSide: BorderSide(color: c.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(YapRadius.md),
        borderSide: BorderSide(color: c.danger, width: 2),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: filled(c.accent, c.onAccent),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: filled(c.accent, c.onAccent),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(YapSpace.tapTarget, YapSpace.tapTarget),
        padding: const EdgeInsets.symmetric(horizontal: YapSpace.xl),
        shape: pill,
        foregroundColor: c.accent,
        side: BorderSide(color: c.border),
        textStyle: text.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(YapSpace.tapTarget, YapSpace.tapTarget),
        padding: const EdgeInsets.symmetric(horizontal: YapSpace.lg),
        shape: pill,
        foregroundColor: c.accent,
        textStyle: text.labelLarge,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(YapSpace.tapTarget, YapSpace.tapTarget),
        foregroundColor: c.text,
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: c.accent,
      foregroundColor: c.onAccent,
      elevation: YapElevation.raised,
      focusElevation: YapElevation.raised,
      hoverElevation: YapElevation.raised,
      highlightElevation: YapElevation.raised,
      shape: shapeMd,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: inverseSurface,
      contentTextStyle: text.bodyMedium?.copyWith(color: onInverse),
      shape: shapeMd,
      elevation: YapElevation.overlay,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: YapElevation.flat,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(YapRadius.sheet),
      ),
      titleTextStyle: text.headlineSmall,
      contentTextStyle: text.bodyMedium,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.surface,
      modalBackgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: YapElevation.flat,
      showDragHandle: true,
      dragHandleColor: c.border,
      dragHandleSize: const Size(36, 4),
      shape: const RoundedRectangleBorder(borderRadius: YapRadius.sheetRadius),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      elevation: YapElevation.flat,
      textStyle: text.bodyLarge,
      shape: shapeMd,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: inverseSurface,
        borderRadius: BorderRadius.circular(YapRadius.xs),
      ),
      textStyle: text.labelMedium?.copyWith(color: onInverse),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.accent,
      linearTrackColor: c.surfaceRaised,
      circularTrackColor: c.surfaceRaised,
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
      shadowColor: Colors.transparent,
      indicatorColor: c.accentSoft,
      indicatorShape: pill,
      height: 72,
      labelTextStyle: WidgetStatePropertyAll(text.labelSmall),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: c.surface,
      indicatorColor: c.accentSoft,
      indicatorShape: pill,
      minWidth: 80,
      selectedIconTheme: IconThemeData(color: c.onAccentSoft),
      unselectedIconTheme: IconThemeData(color: c.textMuted),
      selectedLabelTextStyle: text.labelMedium?.copyWith(color: c.text),
      unselectedLabelTextStyle: text.labelMedium,
    ),
    dividerTheme: DividerThemeData(color: c.divider, thickness: 1, space: 1),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.accent,
      selectionColor: c.accentSoft,
      selectionHandleColor: c.accent,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.dragged)) return c.border;
        if (states.contains(WidgetState.hovered)) {
          return c.border.withValues(alpha: 0.75);
        }
        return c.border.withValues(alpha: 0.45);
      }),
      radius: const Radius.circular(YapRadius.pill),
      thickness: const WidgetStatePropertyAll(6),
    ),
    chipTheme: ChipThemeData(
      brightness: brightness,
      backgroundColor: c.surfaceRaised,
      selectedColor: c.accentSoft,
      disabledColor: c.surfaceRaised,
      labelStyle: WidgetStateTextStyle.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return (text.labelMedium ?? const TextStyle()).copyWith(
          color: selected ? c.onAccentSoft : c.text,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        );
      }),
      secondaryLabelStyle: text.labelMedium?.copyWith(
        color: c.onAccentSoft,
        fontWeight: FontWeight.w600,
      ),
      side: BorderSide.none,
      shape: pill,
      padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm),
    ),
  );
}

final Map<String, ThemeData> _themeCache = {};

/// [yapTheme], built once per (brightness, palette). The app rebuilds on every settings change, and
/// a fresh ThemeData each time would rebuild every themed widget.
ThemeData yapThemeFor(Brightness brightness, String? accent) {
  final palette = paletteFor(accent).id;
  return _themeCache.putIfAbsent(
    '${brightness.name}/$palette',
    () => yapTheme(brightness, accent: palette),
  );
}

extension YapThemeContext on BuildContext {
  /// The colour tokens of the current theme.
  YapColors get yap => Theme.of(this).extension<YapColors>()!;
}
