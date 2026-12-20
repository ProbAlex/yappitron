import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'live_glow.dart';
import 'theme.dart';

/// The round action button in the composer. With something to send it fills with the bubble
/// gradient and glows; with nothing to send it is a quiet circle. It presses in on a spring.
///
/// The mic-to-send morph comes later; this is the button on its own.
class GlowSendButton extends StatefulWidget {
  const GlowSendButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.active = false,
    this.tooltip,
    this.semanticLabel,
    this.size = YapSpace.tapTarget,
  });

  final IconData icon;

  /// Null disables the button.
  final VoidCallback? onPressed;

  /// Whether there is something to send: fills and glows.
  final bool active;

  final String? tooltip;
  final String? semanticLabel;
  final double size;

  @override
  State<GlowSendButton> createState() => _GlowSendButtonState();
}

class _GlowSendButtonState extends State<GlowSendButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _press = AnimationController(
    vsync: this,
    value: 1,
    lowerBound: 0.86,
    upperBound: 1,
  );

  void _down(TapDownDetails _) => YapMotion.spring(context, _press, 0.86);

  void _up() => YapMotion.spring(context, _press, 1);

  void _tap() {
    Haptics.impact();
    widget.onPressed?.call();
  }

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final enabled = widget.onPressed != null;
    final lit = widget.active && enabled;
    final iconColor = !enabled
        ? c.textMuted
        : lit
        ? c.onBubbleMine
        : c.textMuted;

    Widget button = AnimatedBuilder(
      animation: _press,
      builder: (context, child) =>
          Transform.scale(scale: _press.value, child: child),
      child: GestureDetector(
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? _down : null,
        onTapUp: enabled ? (_) => _up() : null,
        onTapCancel: enabled ? _up : null,
        onTap: enabled ? _tap : null,
        child: LiveGlow(
          active: lit,
          child: Container(
            width: widget.size - 8,
            height: widget.size - 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: lit ? c.bubbleGradient : null,
              color: lit ? null : c.surfaceRaised,
            ),
            alignment: Alignment.center,
            child: Icon(widget.icon, size: 22, color: iconColor),
          ),
        ),
      ),
    );

    button = Semantics(
      button: true,
      enabled: enabled,
      label: widget.semanticLabel ?? widget.tooltip,
      onTap: enabled ? _tap : null,
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: Center(child: button),
      ),
    );
    if (widget.tooltip != null) {
      button = Tooltip(message: widget.tooltip!, excludeFromSemantics: true, child: button);
    }
    return FocusableActionDetector(
      enabled: enabled,
      actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) { _tap(); return null; })},
      child: button,
    );
  }
}
