import 'dart:ui';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// A frosted, translucent bar for the top of a scrolling screen or the bottom composer. Content
/// scrolls under it and shows through softly.
///
/// The blur is skipped, and a solid surface is used instead, when [blurEnabled] is false, when
/// the platform asks for more contrast (`MediaQuery.highContrast`, the closest signal Flutter gives
/// for "reduce transparency"), on web (where CanvasKit backdrop blurs trigger WebGL ReadPixels
/// stalls while scrolling), or on Android, iOS or Fuchsia. Native desktop apps keep the frosted
/// blur. The solid colour is the same surface colour at full strength.
class GlassBar extends StatelessWidget {
  const GlassBar({
    super.key,
    required this.child,
    this.blur = 12,
    this.opacity = 0.86,
    this.padding,
    this.bottomHairline = true,
  });

  /// Set to false to force solid bars (for example, from a settings switch).
  static bool blurEnabled = true;

  /// Whether a bar in [context] may blur, taking the platform and the app setting into account.
  static bool blurAllowed(BuildContext context) {
    if (kIsWeb) return false;
    if (!blurEnabled || MediaQuery.highContrastOf(context)) return false;
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.fuchsia) {
      return false;
    }
    return true;
  }

  final Widget child;

  /// Blur radius in logical pixels.
  final double blur;

  /// Strength of the surface tint over the blurred content, 0 to 1.
  final double opacity;

  final EdgeInsetsGeometry? padding;

  /// A hairline under the bar, so its edge reads on any content.
  final bool bottomHairline;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final allowed = blurAllowed(context);
    final body = DecoratedBox(
      decoration: BoxDecoration(
        color: allowed ? c.surface.withValues(alpha: opacity) : c.surface,
        border: bottomHairline
            ? Border(bottom: BorderSide(color: c.divider, width: 0.5))
            : null,
      ),
      child: Padding(padding: padding ?? EdgeInsets.zero, child: child),
    );
    if (!allowed) return body;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: body,
      ),
    );
  }
}
