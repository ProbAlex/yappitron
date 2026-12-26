import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Shared single-ticker shimmer clock for every animating [YapSkeleton] on screen.
///
/// Starts one [Ticker] when the first active skeleton attaches and stops/disposes it as soon as
/// the last active skeleton detaches (or switches to reduced motion), keeping all placeholders
/// visually in sync with zero per-frame widget rebuilds.
class _ShimmerClock extends ChangeNotifier {
  Ticker? _ticker;
  int _clients = 0;
  double _value = 0;

  double get value => _value;

  void attach() {
    _clients++;
    if (_clients == 1) {
      _ticker = Ticker(_onTick)..start();
    }
  }

  void detach() {
    if (_clients <= 0) return;
    _clients--;
    if (_clients == 0) {
      _ticker?.stop();
      _ticker?.dispose();
      _ticker = null;
      _value = 0;
    }
  }

  void _onTick(Duration elapsed) {
    final periodUs = YapMotion.shimmer.inMicroseconds;
    _value = (elapsed.inMicroseconds % periodUs) / periodUs;
    notifyListeners();
  }
}

final _ShimmerClock _shimmerClock = _ShimmerClock();

/// A placeholder block shown while content loads. A soft highlight moves across it. With reduced
/// motion it is a still block of the surface tone.
class YapSkeleton extends StatefulWidget {
  const YapSkeleton({super.key, this.width, this.height = 14, this.radius});

  final double? width;
  final double height;

  /// Corner radius. Defaults to the small radius.
  final BorderRadius? radius;

  @override
  State<YapSkeleton> createState() => _YapSkeletonState();
}

class _YapSkeletonState extends State<YapSkeleton> {
  bool _attached = false;

  void _sync() {
    final want = !YapMotion.reduced(context) && TickerMode.valuesOf(context).enabled;
    if (want == _attached) return;
    _attached = want;
    if (want) {
      _shimmerClock.attach();
    } else {
      _shimmerClock.detach();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void dispose() {
    if (_attached) {
      _attached = false;
      _shimmerClock.detach();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final still = YapMotion.reduced(context);
    return RepaintBoundary(
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: ClipRRect(
          borderRadius: widget.radius ?? BorderRadius.circular(YapRadius.xs),
          child: still
              ? ColoredBox(color: c.surfaceRaised)
              : CustomPaint(
                  painter: _ShimmerPainter(
                    clock: _shimmerClock,
                    base: c.surfaceRaised,
                    highlight: c.surface,
                  ),
                ),
        ),
      ),
    );
  }
}

class _ShimmerPainter extends CustomPainter {
  _ShimmerPainter({
    required this.clock,
    required this.base,
    required this.highlight,
  }) : super(repaint: clock);

  final _ShimmerClock clock;
  final Color base;
  final Color highlight;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final x = clock.value * 3 - 1;
    final gradient = LinearGradient(
      begin: Alignment(x - 1, 0),
      end: Alignment(x + 0.6, 0),
      colors: [base, highlight, base],
      stops: const [0, 0.5, 1],
    );
    canvas.drawRect(rect, Paint()..shader = gradient.createShader(rect));
  }

  @override
  bool shouldRepaint(_ShimmerPainter old) =>
      old.clock != clock || old.base != base || old.highlight != highlight;
}

/// A list-row placeholder: an avatar circle and two lines of text.
class YapSkeletonRow extends StatelessWidget {
  const YapSkeletonRow({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: YapSpace.lg,
        vertical: YapSpace.md,
      ),
      child: Row(
        children: [
          const YapSkeleton(
            width: 40,
            height: 40,
            radius: BorderRadius.all(Radius.circular(20)),
          ),
          const SizedBox(width: YapSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                FractionallySizedBox(
                  widthFactor: 0.55,
                  child: const YapSkeleton(height: 14),
                ),
                const SizedBox(height: YapSpace.sm),
                FractionallySizedBox(
                  widthFactor: 0.8,
                  child: const YapSkeleton(height: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
