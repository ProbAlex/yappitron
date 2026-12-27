// The accent palette picker and its live chat preview. Picking a swatch stores the palette in
// AppSettings.accent through the app, so the whole app re-themes at once. The preview always uses
// the palette it shows, so it changes the moment a swatch is tapped.

import 'package:material_ui/material_ui.dart';

import '../strings/settings.dart';
import '../theme/ghost_bubble.dart';
import '../theme/glow_send_button.dart';
import '../theme/theme.dart';

/// Six round swatches, one per palette, in the order of [yapPalettes]. The chosen one has a ring
/// and a check mark, so the choice is not carried by colour alone.
class AccentPicker extends StatelessWidget {
  const AccentPicker({super.key, required this.selected, required this.onChanged});

  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final current = paletteFor(selected);
    return Wrap(
      spacing: YapSpace.sm,
      runSpacing: YapSpace.sm,
      children: [
        for (final p in yapPalettes)
          _Swatch(
            key: ValueKey('accent-${p.id}'),
            palette: p,
            brightness: brightness,
            selected: p.id == current.id,
            onTap: () => onChanged(p.id),
          ),
      ],
    );
  }
}

class _Swatch extends StatefulWidget {
  const _Swatch({
    super.key,
    required this.palette,
    required this.brightness,
    required this.selected,
    required this.onTap,
  });

  final YapPalette palette;
  final Brightness brightness;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_Swatch> createState() => _SwatchState();
}

class _SwatchState extends State<_Swatch> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed != value && mounted) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final set = widget.palette.of(widget.brightness);
    return Semantics(
      button: true,
      selected: widget.selected,
      label: '${widget.palette.name}${widget.selected ? ', ${SettingsStrings.accentSelected}' : ''}',
      child: ExcludeSemantics(
        child: Tooltip(
          message: widget.palette.name,
          excludeFromSemantics: true,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: widget.onTap,
            onHighlightChanged: _setPressed,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: AnimatedScale(
                  scale: _pressed ? 0.94 : 1,
                  duration: YapMotion.duration(context, YapMotion.fast),
                  curve: YapMotion.enter,
                  child: AnimatedContainer(
                    duration: YapMotion.duration(context, YapMotion.fast),
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [set.bubbleStart, set.bubbleEnd],
                      ),
                      border: Border.all(
                        color: widget.selected ? c.text : Colors.transparent,
                        width: 2,
                      ),
                    ),
                    child: widget.selected
                        ? Icon(Icons.check, size: 20, color: set.onBubble)
                        : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A small chat in [paletteId]: one received bubble, one sent bubble, a ghost bubble being typed
/// and the send button. It is drawn in its own palette and holds still (no loops), so it is a
/// picture, not a live demo.
class ChatPreview extends StatelessWidget {
  const ChatPreview({super.key, required this.paletteId});

  final String paletteId;

  @override
  Widget build(BuildContext context) {
    final outer = Theme.of(context);
    final c = context.yap;
    return ExcludeSemantics(
      child: Theme(
        data: yapThemeFor(outer.brightness, paletteId),
        child: Builder(
          builder: (context) {
            final yap = context.yap;
            final theme = Theme.of(context);
            return MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: yap.canvas,
                  borderRadius: BorderRadius.circular(YapRadius.lg),
                  border: Border.all(color: c.divider, width: 0.6),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(YapSpace.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: _Bubble(
                          text: SettingsStrings.previewReceived,
                          color: yap.bubbleTheirs,
                          textColor: yap.onBubbleTheirs,
                        ),
                      ),
                      const SizedBox(height: YapSpace.sm),
                      Align(
                        alignment: Alignment.centerRight,
                        child: _Bubble(
                          text: SettingsStrings.previewSent,
                          gradient: yap.bubbleGradient,
                          textColor: yap.onBubbleMine,
                        ),
                      ),
                      const SizedBox(height: YapSpace.sm),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: GhostBubble(text: SettingsStrings.previewTyping, caret: false),
                      ),
                      const SizedBox(height: YapSpace.md),
                      Row(
                        children: [
                          Expanded(
                            child: Container(
                              height: YapSpace.tapTarget,
                              alignment: Alignment.centerLeft,
                              padding: const EdgeInsets.symmetric(horizontal: YapSpace.lg),
                              decoration: BoxDecoration(
                                color: yap.surfaceRaised,
                                borderRadius: BorderRadius.circular(YapRadius.pill),
                              ),
                              child: Text(
                                SettingsStrings.previewSend,
                                style: theme.textTheme.bodyMedium?.copyWith(color: yap.textMuted),
                              ),
                            ),
                          ),
                          const SizedBox(width: YapSpace.sm),
                          GlowSendButton(
                            icon: Icons.arrow_upward,
                            active: true,
                            onPressed: null,
                            semanticLabel: SettingsStrings.previewSend,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.text, required this.textColor, this.color, this.gradient});

  final String text;
  final Color textColor;
  final Color? color;
  final Gradient? gradient;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 260),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: gradient == null ? color : null,
          gradient: gradient,
          borderRadius: BorderRadius.circular(YapRadius.bubble),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: YapSpace.lg, vertical: YapSpace.sm),
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: textColor),
          ),
        ),
      ),
    );
  }
}
