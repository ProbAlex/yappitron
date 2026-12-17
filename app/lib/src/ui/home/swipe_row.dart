// Swipe actions for one row (phones only). A drag to the right reveals the start actions (pin,
// read), a drag to the left reveals the end actions (mute, delete). Plain GestureDetector and
// AnimatedSlide, no packages. Only touch drags start it, so a mouse click on desktop never does.

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/haptics.dart';
import '../theme/theme.dart';

/// One action on a row: shown in the swipe panel, and in the row's "..." menu.
class ChatRowAction {
  const ChatRowAction({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.destructive = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  /// Deletes or blocks: drawn in the danger colour.
  final bool destructive;
}

class SwipeRow extends StatefulWidget {
  const SwipeRow({
    super.key,
    required this.child,
    this.startActions = const [],
    this.endActions = const [],
    this.enabled = true,
  });

  final Widget child;

  /// Revealed by a drag to the right (from the left edge).
  final List<ChatRowAction> startActions;

  /// Revealed by a drag to the left (from the right edge).
  final List<ChatRowAction> endActions;

  /// Off on wide layouts, where the row's menu does the same job.
  final bool enabled;

  /// Width of one action in a panel.
  static const double actionWidth = 80;

  /// How far a drag must go before it snaps open, and when the haptic tick fires.
  static const double threshold = 56;

  @override
  State<SwipeRow> createState() => _SwipeRowState();
}

class _SwipeRowState extends State<SwipeRow> {
  double _offset = 0;
  bool _dragging = false;
  bool _ticked = false;

  double get _startWidth => widget.startActions.length * SwipeRow.actionWidth;
  double get _endWidth => widget.endActions.length * SwipeRow.actionWidth;

  void _close() => setState(() => _offset = 0);

  void _dragStart(DragStartDetails _) {
    _dragging = true;
    _ticked = false;
  }

  void _dragUpdate(DragUpdateDetails d) {
    final next = (_offset + d.delta.dx)
        .clamp(-_endWidth, _startWidth)
        .toDouble();
    if (!_ticked && next.abs() >= SwipeRow.threshold) {
      _ticked = true;
      Haptics.tick();
    }
    if (next.abs() < SwipeRow.threshold) _ticked = false;
    setState(() => _offset = next);
  }

  void _dragEnd(DragEndDetails _) {
    _dragging = false;
    final double target;
    if (_offset > SwipeRow.threshold && widget.startActions.isNotEmpty) {
      target = _startWidth;
    } else if (_offset < -SwipeRow.threshold && widget.endActions.isNotEmpty) {
      target = -_endWidth;
    } else {
      target = 0;
    }
    setState(() => _offset = target);
  }

  @override
  Widget build(BuildContext context) {
    final active =
        widget.enabled &&
        (widget.startActions.isNotEmpty || widget.endActions.isNotEmpty);
    if (!active) return widget.child;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final open = _offset != 0;
        final moving = _dragging
            ? Duration.zero
            : YapMotion.duration(context, YapMotion.medium);
        return ClipRect(
          child: Stack(
            children: [
              if (widget.startActions.isNotEmpty)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: _startWidth,
                  child: _Panel(actions: widget.startActions, onAction: _close),
                ),
              if (widget.endActions.isNotEmpty)
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: _endWidth,
                  child: _Panel(actions: widget.endActions, onAction: _close),
                ),
              GestureDetector(
                supportedDevices: {PointerDeviceKind.touch},
                onHorizontalDragStart: _dragStart,
                onHorizontalDragUpdate: _dragUpdate,
                onHorizontalDragEnd: _dragEnd,
                child: AnimatedSlide(
                  offset: Offset(width == 0 ? 0 : _offset / width, 0),
                  duration: moving,
                  curve: YapMotion.enter,
                  child: Material(
                    color: context.yap.canvas,
                    child: Stack(
                      children: [
                        widget.child,
                        // While open, a tap on the row closes it instead of opening the chat.
                        if (open)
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
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.actions, required this.onAction});
  final List<ChatRowAction> actions;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Row(
      children: [
        for (final a in actions)
          SizedBox(
            width: SwipeRow.actionWidth,
            child: Material(
              color: a.destructive ? c.danger : c.surfaceRaised,
              child: InkWell(
                onTap: () {
                  onAction();
                  a.onPressed();
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: YapSpace.xs),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(a.icon, color: a.destructive ? c.onDanger : c.text),
                      const SizedBox(height: YapSpace.xxs),
                      Text(
                        a.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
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
      ],
    );
  }
}
