// Swipe actions for one row (touch / phones only). A drag to the right reveals the start actions
// (pin, read), a drag to the left reveals the end actions (mute, delete or leave). The row slides
// with a single AnimationController and Transform.translate, so only the transform is redrawn,
// never the row layout. A RawGestureDetector shares a gesture arena team with the row's long-press
// menu target: once the horizontal drag passes the touch slop it wins at once and cancels the
// long press. Only touch pointers start a swipe; a mouse or trackpad never does.

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/haptics.dart';
import '../theme/theme.dart';
import '../widgets/action_menu.dart';

class SwipeRow extends StatefulWidget {
  const SwipeRow({
    super.key,
    required this.child,
    this.startActions = const [],
    this.endActions = const [],
    this.enabled = true,
    this.onDragStart,
  });

  final Widget child;

  /// Revealed by a drag to the right (from the left edge).
  final List<YapMenuAction> startActions;

  /// Revealed by a drag to the left (from the right edge).
  final List<YapMenuAction> endActions;

  /// Off on desktop and wide layouts, where the row's menu does the same job.
  final bool enabled;

  /// Called when a horizontal swipe starts, so a pressed row can drop its press feedback.
  final VoidCallback? onDragStart;

  /// Width of one action in a panel.
  static const double actionWidth = 80;

  /// How far a drag must go before it counts as opening, and when the haptic tick fires.
  static const double threshold = 56;

  @override
  State<SwipeRow> createState() => _SwipeRowState();
}

class _SwipeRowState extends State<SwipeRow> with SingleTickerProviderStateMixin {
  final GestureArenaTeam _team = GestureArenaTeam();
  late final AnimationController _slide = AnimationController.unbounded(vsync: this);
  bool _open = false;
  bool _ticked = false;
  bool _closingFromLayout = false;
  bool _reduced = false;
  bool _deactivated = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = YapMotion.reduced(context);
  }

  @override
  void activate() {
    super.activate();
    _deactivated = false;
  }

  @override
  void deactivate() {
    _deactivated = true;
    super.deactivate();
  }

  double get _startWidth => widget.startActions.length * SwipeRow.actionWidth;
  double get _endWidth => widget.endActions.length * SwipeRow.actionWidth;

  bool get _active =>
      widget.enabled && (widget.startActions.isNotEmpty || widget.endActions.isNotEmpty);

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(SwipeRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_active) {
      _closingFromLayout = true;
      _slide.stop();
      _slide.value = 0;
      _open = false;
      _ticked = false;
      _closingFromLayout = false;
      return;
    }
    final clamped = _slide.value.clamp(-_endWidth, _startWidth).toDouble();
    if (clamped != _slide.value) _slide.value = clamped;
    if (_slide.value.abs() < 0.5 && _open) _open = false;
  }

  void _close() => _animateTo(0);

  void _closeImmediately() {
    _slide.stop();
    _slide.value = 0;
    _ticked = false;
    if (_open) setState(() => _open = false);
  }

  void _animateTo(double target) {
    if (!mounted || _deactivated) return;
    _slide.stop();
    if (_reduced) {
      _slide.value = target;
      _finish(target);
      return;
    }
    _slide
        .animateTo(target, duration: YapMotion.medium, curve: YapMotion.enter)
        .whenCompleteOrCancel(() {
      if (mounted) _finish(_slide.value);
    });
  }

  void _finish(double value) {
    if (_closingFromLayout) return;
    final open = value.abs() > 0.5;
    if (open != _open) setState(() => _open = open);
  }

  void _dragStart(DragStartDetails _) {
    widget.onDragStart?.call();
    _slide.stop();
    _ticked = false;
  }

  void _dragUpdate(DragUpdateDetails d) {
    final next = (_slide.value + d.delta.dx).clamp(-_endWidth, _startWidth).toDouble();
    if (!_ticked && next.abs() >= SwipeRow.threshold) {
      _ticked = true;
      Haptics.tick();
    }
    if (next.abs() < SwipeRow.threshold) _ticked = false;
    _slide.value = next;
    final open = next.abs() > 0.5;
    if (open != _open) setState(() => _open = open);
  }

  void _dragEnd(DragEndDetails d) {
    final velocity = d.primaryVelocity ?? 0;
    final double target;
    if ((velocity < -300 || _slide.value < -SwipeRow.threshold) && widget.endActions.isNotEmpty) {
      target = -_endWidth;
    } else if ((velocity > 300 || _slide.value > SwipeRow.threshold) && widget.startActions.isNotEmpty) {
      target = _startWidth;
    } else {
      target = 0;
    }
    _animateTo(target);
  }

  void _dragCancel() => _animateTo(0);

  @override
  Widget build(BuildContext context) {
    if (!_active) return widget.child;
    final canvas = context.yap.canvas;
    return YapSwipeGestureScope(
      team: _team,
      child: ClipRect(
        child: Stack(
          children: [
            if (widget.startActions.isNotEmpty)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: _startWidth,
                child: ExcludeSemantics(
                  excluding: !_open || _slide.value <= 0,
                  child: _Panel(actions: widget.startActions, onAction: _closeImmediately),
                ),
              ),
            if (widget.endActions.isNotEmpty)
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                width: _endWidth,
                child: ExcludeSemantics(
                  excluding: !_open || _slide.value >= 0,
                  child: _Panel(actions: widget.endActions, onAction: _closeImmediately),
                ),
              ),
            RawGestureDetector(
              // Defer to the child so the revealed panels under the moved row receive taps.
              behavior: HitTestBehavior.deferToChild,
              gestures: {
                HorizontalDragGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
                  () => HorizontalDragGestureRecognizer(
                    supportedDevices: const {PointerDeviceKind.touch},
                  ),
                  (recognizer) {
                    recognizer.team ??= _team;
                    recognizer
                      ..onStart = _dragStart
                      ..onUpdate = _dragUpdate
                      ..onEnd = _dragEnd
                      ..onCancel = _dragCancel;
                  },
                ),
              },
              child: ExcludeSemantics(
                // While open, the panels are the actions on offer; the row and its tap-to-close
                // overlay stay out of their way for screen readers and browser hit testing.
                excluding: _open,
                child: AnimatedBuilder(
                  animation: _slide,
                  // The row subtree is built once per rebuild, not once per animation frame.
                  child: RepaintBoundary(
                    child: Material(
                      color: canvas,
                      child: Stack(
                        children: [
                          widget.child,
                          // While open, a tap on the row closes it instead of opening the chat.
                          if (_open)
                            Positioned.fill(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: _close,
                                child: const SizedBox.expand(),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  builder: (context, child) => Transform.translate(
                    offset: Offset(_slide.value, 0),
                    child: child,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.actions, required this.onAction});
  final List<YapMenuAction> actions;
  final VoidCallback onAction;

  void _run(YapMenuAction a) {
    onAction();
    a.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final a in actions)
          SizedBox(
            width: SwipeRow.actionWidth,
            child: Material(
              color: a.destructive ? c.danger : c.surfaceRaised,
              child: Semantics(
                button: true,
                label: a.label,
                onTap: () => _run(a),
                excludeSemantics: true,
                child: InkWell(
                  onTap: () => _run(a),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: YapSpace.xs),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(a.icon, color: a.destructive ? c.onDanger : c.text),
                        const SizedBox(height: YapSpace.xxs),
                        Text(
                          a.label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: a.destructive ? c.onDanger : c.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
