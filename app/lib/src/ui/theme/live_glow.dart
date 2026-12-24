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
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: YapMotion.breath,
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
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return widget.child;
    final color = widget.color ?? context.yap.glow;
    final still = YapMotion.reduced(context);
    return AnimatedBuilder(
      animation: _breath,
      child: widget.child,
      builder: (context, child) {
        // Steady at mid strength when motion is reduced; breathes between two strengths otherwise.
        final t = still ? 0.5 : Curves.easeInOut.transform(_breath.value);
        return DecoratedBox(
          decoration: BoxDecoration(
            shape: widget.circle ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: widget.circle ? null : widget.borderRadius,
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: 0.16 + 0.20 * t),
                // Static mid-strength geometry: only the shadow opacity animates, so the blur is
                // not re-rasterized every frame.
                blurRadius: widget.spread * 0.85,
                spreadRadius: 2,
              ),
            ],
          ),
          child: child,
        );
      },
    );
  }
}
