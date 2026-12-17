import 'package:material_ui/material_ui.dart';

/// Spacing on a 4dp base. Use these instead of raw numbers in new UI code.
abstract final class YapSpace {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 48;

  /// Side gutter on phones. Tablets and desktop use [gutterWide].
  static const double gutter = 16;
  static const double gutterWide = 24;

  /// Minimum touch and click target. Every tappable control is at least this big.
  static const double tapTarget = 48;
}

/// Corner radii. One family: small things get small radii, bubbles and sheets get the large ones.
abstract final class YapRadius {
  static const double xs = 6;
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 20;
  static const double bubble = 18;
  static const double pill = 999;

  static const BorderRadius cardRadius = BorderRadius.all(Radius.circular(md));
  static const BorderRadius sheetRadius = BorderRadius.vertical(
    top: Radius.circular(lg),
  );
}

/// Layout widths.
abstract final class YapLayout {
  /// Widest a single column of content grows on desktop (settings, auth, device lists).
  static const double maxContentWidth = 640;

  /// Widest the chat column grows, centred in the chat pane.
  static const double maxChatWidth = 760;

  /// Width of the chat list pane on medium and expanded screens.
  static const double listPaneWidth = 360;
}

/// Elevation: flat by default. Structure comes from [YapColors.border] and surface tone;
/// only menus, sheets and dialogs lift, and they use a single soft shadow.
abstract final class YapElevation {
  static const double flat = 0;
  static const double raised = 1;
  static const double overlay = 3;
}
