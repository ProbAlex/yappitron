import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Wraps [child] in a soft glow that means "this is live": a typing preview, a speaking ring,
/// a recording, a send button with something to send.
///
/// While [active] the glow breathes, slowly, in a loop. That loop is the only looping motion in the
/// app, and it stops when [active] turns off. With reduced motion on, the glow stays at a steady
/// level and does not move. With [active] off, nothing is drawn around the child.
class LiveGlow extends StatefulWidget {
  const LiveGlow({
    super.key,
    required this.active,
    required this.child,
    this.color,
    this.circle = true,
    this.borderRadius,
    this.spread = 14,
  });

  final bool active;
  final Widget child;

  /// Glow colour. Defaults to the theme's glow token.
  final Color? color;

  /// Draw the glow around a circle (true) or around [borderRadius] (false).
  final bool circle;
  final BorderRadius? borderRadius;

  /// Blur radius of the glow at its strongest, in logical pixels.
  final double spread;

  @override
  State<LiveGlow> createState() => _LiveGlowState();
}

class _LiveGlowState extends State<LiveGlow>
    with SingleTickerProviderStateMixin {
  /// Peak alpha baked into the static blurred shadow layer; the breathing opacity scales it
  /// between [_minOpacity] (0.16 effective alpha) and 1.0 (0.36 effective alpha).
  static const double _peakAlpha = 0.36;
  static const double _minOpacity = 0.16 / _peakAlpha;

  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: YapMotion.breath,
  );
  late final CurvedAnimation _curved = CurvedAnimation(
    parent: _breath,
    curve: Curves.easeInOut,
  );
  late final Animation<double> _opacity = _curved.drive(
    Tween<double>(begin: _minOpacity, end: 1.0),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(LiveGlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final run = widget.active && !YapMotion.reduced(context);
    if (run) {
      if (!_breath.isAnimating) _breath.repeat(reverse: true);
    } else {
      _breath.stop();
      _breath.value = 0.5;
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return widget.child;
    final color = widget.color ?? context.yap.glow;
    // The blurred shadow is rasterized once inside its own RepaintBoundary and composited via
    // FadeTransition's OpacityLayer, so breathing never re-executes the Gaussian blur per frame.
    // The outer RepaintBoundary isolates the opacity layer updates from widget.child and ancestors.
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: FadeTransition(
                opacity: _opacity,
                child: RepaintBoundary(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: widget.circle
                          ? BoxShape.circle
                          : BoxShape.rectangle,
                      borderRadius: widget.circle ? null : widget.borderRadius,
                      boxShadow: [
                        BoxShadow(
                          color: color.withValues(alpha: _peakAlpha),
                          blurRadius: widget.spread * 0.85,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        widget.child,
      ],
    );
  }
}
