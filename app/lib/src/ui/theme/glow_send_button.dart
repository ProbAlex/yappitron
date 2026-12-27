import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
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

class _GlowSendButtonState extends State<GlowSendButton> {
  bool _pressed = false;
  bool _focusHighlight = false;

  void _setPressed(bool value) {
    if (_pressed != value && mounted) setState(() => _pressed = value);
  }

  void _tap() {
    Haptics.impact();
    widget.onPressed?.call();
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

    Widget button = AnimatedScale(
      scale: enabled && _pressed ? 0.94 : 1,
      duration: YapMotion.duration(context, YapMotion.fast),
      curve: YapMotion.enter,
      child: GestureDetector(
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => _setPressed(true) : null,
        onTapUp: enabled ? (_) => _setPressed(false) : null,
        onTapCancel: enabled ? () => _setPressed(false) : null,
        onTap: enabled ? _tap : null,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            // Static composited shadow that fades in/out on active transitions only, avoiding an
            // infinite 60 fps breathing loop while the user types.
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: lit ? 1 : 0,
                  duration: YapMotion.duration(context, YapMotion.fast),
                  curve: YapMotion.enter,
                  child: RepaintBoundary(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: c.glow.withValues(alpha: 0.24),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Container(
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
          ],
        ),
      ),
    );

    button = Semantics(
      button: true,
      enabled: enabled,
      label: widget.semanticLabel ?? widget.tooltip,
      onTap: enabled ? _tap : null,
      child: Container(
        width: widget.size,
        height: widget.size,
        decoration: _focusHighlight
            ? BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: c.accent, width: 2),
              )
            : null,
        child: Center(child: button),
      ),
    );
    if (widget.tooltip != null) {
      button = Tooltip(message: widget.tooltip!, excludeFromSemantics: true, child: button);
    }
    return FocusableActionDetector(
      enabled: enabled,
      onShowFocusHighlight: (show) {
        if (_focusHighlight != show) {
          setState(() => _focusHighlight = show);
        }
      },
      actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) { _tap(); return null; })},
      child: button,
    );
  }
}
