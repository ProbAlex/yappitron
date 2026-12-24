import 'dart:ui' show SemanticsHitTestBehavior;

import 'package:material_ui/material_ui.dart';

import 'bubble_cluster.dart';
import 'live_glow.dart';
import 'theme.dart';

/// The typing preview: what someone is typing, shown before they send it.
///
/// It sits in a translucent bubble with a glowing caret. New letters ease in one after another,
/// so the words appear as they are typed. When the message is sent, the real bubble replaces it.
/// See docs/DESIGN_SYSTEM.md, "Ghost bubble".
class GhostBubble extends StatefulWidget {
  const GhostBubble({
    super.key,
    required this.text,
    this.mine = false,
    this.position = BubblePosition.single,
    this.caret = true,
    this.semanticsLabel,
  });

  /// The text so far. Growing text eases in; shrinking text appears at once.
  final String text;

  /// Which side the bubble sits on. Your own preview is rare, so the default is the other side.
  final bool mine;
  final BubblePosition position;
  final bool caret;

  /// Read by screen readers. Defaults to the text.
  final String? semanticsLabel;

  @override
  State<GhostBubble> createState() => _GhostBubbleState();
}

class _GhostBubbleState extends State<GhostBubble>
    with TickerProviderStateMixin {
  late final AnimationController _ease = AnimationController(
    vsync: this,
    duration: YapMotion.letter,
    value: 1,
  );

  /// Characters that are already on screen at full strength. Anything after them eases in.
  int _settled = 0;

  @override
  void initState() {
    super.initState();
    _settled = widget.text.length;
  }

  @override
  void didUpdateWidget(GhostBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    final text = widget.text;
    final before = oldWidget.text;
    if (text.length > before.length && text.startsWith(before)) {
      if (YapMotion.reduced(context)) {
        // No motion: jump the new letters to settled without starting the controller.
        _settled = before.length;
        _ease.value = 1;
      } else {
        _settled = before.length;
        _ease.forward(from: 0);
      }
    } else {
      _settled = text.length;
      _ease.value = 1;
    }
  }

  @override
  void dispose() {
    _ease.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final reduced = YapMotion.reduced(context);
    final text = widget.text;
    final settled = _settled.clamp(0, text.length);
    final prefix = text.substring(0, settled);
    final fresh = [
      for (final r in text.substring(settled).runes) String.fromCharCode(r),
    ];
    final base = (Theme.of(context).textTheme.bodyLarge ?? const TextStyle())
        .copyWith(color: c.text);

    final fill = c.accent.withValues(alpha: 0.10);
    final edge = c.accent.withValues(alpha: 0.32);
    final radius = BubbleCluster.radii(
      mine: widget.mine,
      position: widget.position,
    );

    Widget textSpan(double v) => Text.rich(
      TextSpan(
        style: base,
        children: [
          TextSpan(text: prefix),
          for (var i = 0; i < fresh.length; i++)
            TextSpan(
              text: fresh[i],
              style: reduced || v >= 1
                  ? base
                  : base.copyWith(
                      color: base.color!.withValues(
                        alpha: _letterAlpha(v, i),
                      ),
                    ),
            ),
          if (widget.caret)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: _Caret(color: c.glow, still: reduced),
            ),
        ],
      ),
    );

    // Flutter web exposes a leaf label as plain text, not an aria-label. Keeping an (empty)
    // child node makes this a labelled group on the web, while the visual text stays excluded.
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: widget.semanticsLabel ?? text,
      liveRegion: false,
      child: Semantics(
        container: true,
        hitTestBehavior: SemanticsHitTestBehavior.transparent,
        child: ExcludeSemantics(
          child: Align(
            alignment: widget.mine ? Alignment.centerRight : Alignment.centerLeft,
            child: LiveGlow(
              active: text.isNotEmpty,
              circle: false,
              borderRadius: radius,
              spread: 12,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 520),
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                decoration: BoxDecoration(
                  color: fill,
                  borderRadius: radius,
                  border: Border.all(color: edge),
                ),
                // Only rebuild while new letters are easing in; settled text is static.
                child: reduced || fresh.isEmpty
                    ? textSpan(1)
                    : AnimatedBuilder(
                        animation: _ease,
                        builder: (context, _) => textSpan(_ease.value),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Letter [i] of the fresh run eases in, each a little after the one before it.
  static double _letterAlpha(double v, int i) {
    final start = (i * 0.06).clamp(0.0, 0.5);
    final t = ((v - start) / 0.5).clamp(0.0, 1.0);
    return Curves.easeIn.transform(t);
  }
}

/// The caret: a thin bar that glows and blinks while the person types. Still when motion is
/// reduced.
class _Caret extends StatefulWidget {
  const _Caret({required this.color, required this.still});

  final Color color;
  final bool still;

  @override
  State<_Caret> createState() => _CaretState();
}

class _CaretState extends State<_Caret> with SingleTickerProviderStateMixin {
  late final AnimationController _blink = AnimationController(
    vsync: this,
    duration: YapMotion.breath,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.still || YapMotion.reduced(context)) {
      _blink.stop();
      _blink.value = 1;
    } else if (!_blink.isAnimating) {
      _blink.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _blink,
      builder: (context, _) => Container(
        width: 2,
        height: 18,
        margin: const EdgeInsets.only(left: 2),
        decoration: BoxDecoration(
          color: widget.color.withValues(alpha: 0.35 + 0.65 * _blink.value),
          borderRadius: BorderRadius.circular(1),
          boxShadow: [
            BoxShadow(
              color: widget.color.withValues(alpha: 0.5 * _blink.value),
              blurRadius: 6,
            ),
          ],
        ),
      ),
    );
  }
}

/// The three-dot indicator: "someone is typing" without the words. Three dots take turns to rise
/// and glow. Still when motion is reduced.
class GhostDots extends StatefulWidget {
  const GhostDots({
    super.key,
    this.mine = false,
    this.position = BubblePosition.single,
    this.semanticsLabel,
  });

  final bool mine;
  final BubblePosition position;
  final String? semanticsLabel;

  @override
  State<GhostDots> createState() => _GhostDotsState();
}

class _GhostDotsState extends State<GhostDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _wave = AnimationController(
    vsync: this,
    duration: YapMotion.breath,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (YapMotion.reduced(context)) {
      _wave.stop();
      _wave.value = 0;
    } else if (!_wave.isAnimating) {
      _wave.repeat();
    }
  }

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final radius = BubbleCluster.radii(
      mine: widget.mine,
      position: widget.position,
    );
    // See GhostBubble: the empty child gives the label an aria-label on the web.
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: widget.semanticsLabel ?? 'Typing',
      child: Semantics(
        container: true,
        hitTestBehavior: SemanticsHitTestBehavior.transparent,
        child: ExcludeSemantics(
          child: Align(
            alignment: widget.mine ? Alignment.centerRight : Alignment.centerLeft,
            child: LiveGlow(
              active: true,
              circle: false,
              borderRadius: radius,
              spread: 10,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: c.accent.withValues(alpha: 0.10),
                  borderRadius: radius,
                  border: Border.all(color: c.accent.withValues(alpha: 0.32)),
                ),
                child: AnimatedBuilder(
                  animation: _wave,
                  builder: (context, _) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < 3; i++)
                        Padding(
                          padding: EdgeInsets.only(right: i == 2 ? 0 : 5),
                          child: _Dot(color: c.glow, level: _level(i)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 0 to 1: how far up and bright dot [i] is at this point in the wave.
  double _level(int i) {
    if (YapMotion.reduced(context)) return 0.5;
    final phase = (_wave.value - i * 0.18) % 1.0;
    final p = phase < 0 ? phase + 1 : phase;
    return p < 0.5 ? p * 2 : (1 - p) * 2;
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color, required this.level});

  final Color color;
  final double level;

  @override
  Widget build(BuildContext context) {
    return Transform.translate(
      offset: Offset(0, -3 * level),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color.withValues(alpha: 0.35 + 0.65 * level),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.45 * level),
              blurRadius: 6,
            ),
          ],
        ),
      ),
    );
  }
}
