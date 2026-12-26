// The first-load entrance for chat rows: a staggered fade and rise of 180 ms. Only the rows on
// screen at first load animate (the list turns this off after that). Reduced motion turns it off.

import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

class RowEntrance extends StatefulWidget {
  const RowEntrance({
    super.key,
    required this.index,
    required this.enabled,
    required this.child,
  });

  /// Position in the list: later rows start a little later (30 ms each, at most 8 steps).
  final int index;
  final bool enabled;
  final Widget child;

  static const Duration duration = Duration(milliseconds: 180);
  static const Duration step = Duration(milliseconds: 30);

  @override
  State<RowEntrance> createState() => _RowEntranceState();
}

class _RowEntranceState extends State<RowEntrance>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _curve;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!widget.enabled || YapMotion.reduced(context)) return;
    final controller = _controller = AnimationController(
      vsync: this,
      duration: RowEntrance.duration,
    );
    _curve = CurvedAnimation(parent: controller, curve: YapMotion.enter);
    final delay = RowEntrance.step * (widget.index < 8 ? widget.index : 8);
    Future<void>.delayed(delay, () {
      if (mounted && _controller == controller) controller.forward();
    });
  }

  @override
  void dispose() {
    _curve?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = _curve;
    if (curve == null) return widget.child;
    return AnimatedBuilder(
      animation: curve,
      builder: (context, child) => Opacity(
        opacity: curve.value,
        child: Transform.translate(
          offset: Offset(0, (1 - curve.value) * 8),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}
