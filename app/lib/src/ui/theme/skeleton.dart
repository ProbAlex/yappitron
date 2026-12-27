import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Shared single-ticker pulse animation for every animating [YapSkeleton] on screen.
///
/// Starts one [Ticker] when the first active skeleton attaches and stops/disposes it as soon as
/// the last active skeleton detaches (or switches to reduced motion), driving GPU-composited
/// [FadeTransition] layers with zero per-frame widget rebuilds and zero shader allocations.
class _PulseClock extends Animation<double>
    with AnimationLocalListenersMixin, AnimationLocalStatusListenersMixin {
  Ticker? _ticker;
  int _clients = 0;
  double _value = 0.7;

  @override
  double get value => _value;

  @override
  AnimationStatus get status =>
      _clients > 0 ? AnimationStatus.forward : AnimationStatus.dismissed;

  @override
  void didRegisterListener() {}

  @override
  void didUnregisterListener() {}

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
      _value = 0.7;
    }
  }

  void _onTick(Duration elapsed) {
    final periodUs = YapMotion.shimmer.inMicroseconds;
    final phase = (elapsed.inMicroseconds % periodUs) / periodUs;
    final wave = 0.5 - 0.5 * math.cos(phase * 2 * math.pi);
    _value = 0.45 + 0.50 * wave;
    notifyListeners();
  }
}

final _PulseClock _pulseClock = _PulseClock();

/// A placeholder block shown while content loads. Pulses gently via a composited opacity layer.
/// With reduced motion it is a still block of the surface tone.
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
    final want =
        !YapMotion.reduced(context) && TickerMode.valuesOf(context).enabled;
    if (want == _attached) return;
    _attached = want;
    if (want) {
      _pulseClock.attach();
    } else {
      _pulseClock.detach();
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
      _pulseClock.detach();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final still = YapMotion.reduced(context);
    final radius = widget.radius ?? BorderRadius.circular(YapRadius.xs);
    final Widget surface = radius == BorderRadius.zero
        ? ColoredBox(color: c.surfaceRaised)
        : DecoratedBox(
            decoration: BoxDecoration(
              color: c.surfaceRaised,
              borderRadius: radius,
            ),
          );
    final Widget sized = SizedBox(
      width: widget.width,
      height: widget.height,
      child: surface,
    );
    return RepaintBoundary(
      child: still
          ? sized
          : FadeTransition(opacity: _pulseClock, child: sized),
    );
  }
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
