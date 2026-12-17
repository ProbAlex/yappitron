import 'package:material_ui/material_ui.dart';

import 'theme.dart';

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

class _YapSkeletonState extends State<YapSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: YapMotion.shimmer,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (YapMotion.reduced(context)) {
      _sweep.stop();
    } else if (!_sweep.isAnimating) {
      _sweep.repeat();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final still = YapMotion.reduced(context);
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: ClipRRect(
        borderRadius: widget.radius ?? BorderRadius.circular(YapRadius.xs),
        child: still
            ? ColoredBox(color: c.surfaceRaised)
            : AnimatedBuilder(
                animation: _sweep,
                builder: (context, _) {
                  final x = _sweep.value * 3 - 1;
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.surfaceRaised,
                      gradient: LinearGradient(
                        begin: Alignment(x - 1, 0),
                        end: Alignment(x + 0.6, 0),
                        colors: [c.surfaceRaised, c.surface, c.surfaceRaised],
                        stops: const [0, 0.5, 1],
                      ),
                    ),
                  );
                },
              ),
      ),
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
