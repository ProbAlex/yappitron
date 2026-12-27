import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'bubble_cluster.dart';
import 'live_glow.dart';
import 'theme.dart';

/// A tappable surface with a short press scale. Only the transform animates (through
/// [AnimatedScale]), so pressing never reflows the layout; reduced motion jumps straight there.
/// The child keeps at least [minHeight] (48 dp by default) and the ink sits on the nearest
/// [Material], so the splash stays visible.
class YapPressable extends StatefulWidget {
  const YapPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.borderRadius,
    this.decoration,
    this.padding = EdgeInsets.zero,
    this.minHeight = YapSpace.tapTarget,
    this.semanticLabel,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final BorderRadius? borderRadius;

  /// Painted on the nearest [Material] under the ink. When set, [borderRadius] defaults to the
  /// decoration's radius.
  final BoxDecoration? decoration;
  final EdgeInsetsGeometry padding;
  final double minHeight;

  /// When set, the control is one labelled button and the child is left out of semantics.
  final String? semanticLabel;

  @override
  State<YapPressable> createState() => _YapPressableState();
}

class _YapPressableState extends State<YapPressable> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed != value && mounted) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    final radius =
        widget.borderRadius ??
        (widget.decoration?.borderRadius as BorderRadius?);
    Widget content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: widget.minHeight),
      child: Padding(padding: widget.padding, child: widget.child),
    );
    if (widget.decoration != null) {
      content = Ink(decoration: widget.decoration, child: content);
    }
    final tappable = InkWell(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      borderRadius: radius,
      onHighlightChanged: enabled ? _setPressed : null,
      child: content,
    );
    Widget result = AnimatedScale(
      scale: enabled && _pressed ? 0.97 : 1,
      duration: YapMotion.duration(context, YapMotion.fast),
      curve: YapMotion.enter,
      child: tappable,
    );
    if (widget.semanticLabel != null) {
      result = Semantics(
        button: true,
        enabled: enabled,
        label: widget.semanticLabel,
        onTap: enabled ? widget.onTap : null,
        child: ExcludeSemantics(child: result),
      );
    }
    return result;
  }
}

/// Provides live profile picture bytes by username to [YapAvatar] widgets below it.
class YapAvatarsScope extends InheritedNotifier<Listenable> {
  const YapAvatarsScope({
    super.key,
    required Listenable listenable,
    required this.bytesFor,
    required super.child,
  }) : super(notifier: listenable);

  final Uint8List? Function(String name) bytesFor;

  static Uint8List? bytesOf(BuildContext context, String name) {
    final scope = context.dependOnInheritedWidgetOfExactType<YapAvatarsScope>();
    return scope?.bytesFor(name);
  }
}

/// Round avatar: shows the person's profile picture when available, or the first letter of their
/// name on a deterministic gradient (see [memberColorFor]). With [live] set, a glow rings it, for
/// someone who is typing or speaking.
class YapAvatar extends StatelessWidget {
  const YapAvatar({
    super.key,
    required this.name,
    this.size = medium,
    this.semanticLabel,
    this.live = false,
    this.imageBytes,
    this.showPhoto = true,
  });

  static const double small = 28;
  static const double medium = 40;
  static const double large = 56;
  static const double xl = 72;

  /// Space the live ring takes from the avatar's size.
  static const double _ringWidth = 2;

  final String name;
  final double size;

  /// Read out by screen readers. Defaults to [name].
  final String? semanticLabel;

  /// Rings the avatar with a breathing glow. Use for someone who is typing or speaking now.
  final bool live;

  /// Explicit image bytes to display instead of looking up [name] in [YapAvatarsScope].
  final Uint8List? imageBytes;

  /// Whether to look up a profile picture from [YapAvatarsScope]. Set to false for group names so
  /// a group that shares a username never displays that user's photo.
  final bool showPhoto;

  /// The one-letter initial for [name]. Empty names show "?".
  static String initialFor(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '?';
    return String.fromCharCode(trimmed.runes.first).toUpperCase();
  }

  /// The two ends of the avatar gradient for [name]. The start is the member colour itself, so
  /// white or black initials keep their contrast there; the end is a little deeper.
  static (Color, Color) gradientFor(YapColors colors, String name) {
    final m = memberColorFor(colors, name);
    return (m, Color.lerp(m, const Color(0xFF000000), 0.14)!);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final (start, end) = gradientFor(colors, name);
    final foreground = onGradientFor(start, end);
    final inner = live ? size - 2 * _ringWidth - 2 : size;
    final bytes =
        imageBytes ?? (showPhoto ? YapAvatarsScope.bytesOf(context, name) : null);

    Widget circle = Container(
      width: inner,
      height: inner,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [start, end],
        ),
      ),
      child: Text(
        initialFor(name),
        textScaler: TextScaler.noScaling,
        style: TextStyle(
          color: foreground,
          fontSize: inner * 0.44,
          fontWeight: FontWeight.w600,
          height: 1,
        ),
      ),
    );

    if (bytes != null && bytes.isNotEmpty) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final cachePx = (inner * dpr).round().clamp(32, 320);
      final reduced = YapMotion.reduced(context);
      circle = SizedBox(
        width: inner,
        height: inner,
        child: ClipOval(
          child: Stack(
            fit: StackFit.expand,
            children: [
              circle,
              Image.memory(
                bytes,
                width: inner,
                height: inner,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                filterQuality: FilterQuality.medium,
                cacheWidth: cachePx,
                cacheHeight: cachePx,
                frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
                  if (wasSynchronouslyLoaded || reduced) {
                    return frame == null ? const SizedBox.shrink() : child;
                  }
                  return AnimatedOpacity(
                    opacity: frame == null ? 0 : 1,
                    duration: YapMotion.fast,
                    curve: YapMotion.enter,
                    child: child,
                  );
                },
                errorBuilder: (context, error, stackTrace) =>
                    const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      );
    }

    final Widget body = live
        ? RepaintBoundary(
            child: LiveGlow(
              active: true,
              spread: 8,
              child: Container(
                width: size,
                height: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: colors.glow, width: _ringWidth),
                ),
                child: circle,
              ),
            ),
          )
        : circle;
    return Semantics(
      label: semanticLabel ?? name,
      image: true,
      child: ExcludeSemantics(child: body),
    );
  }
}

/// Black or white, whichever keeps at least the worse of the two contrast ratios highest across
/// both ends of a gradient.
Color onGradientFor(Color start, Color end) {
  double worst(Color fg) {
    double ratio(Color bg) {
      final hi = fg.computeLuminance() > bg.computeLuminance()
          ? fg.computeLuminance()
          : bg.computeLuminance();
      final lo = fg.computeLuminance() > bg.computeLuminance()
          ? bg.computeLuminance()
          : fg.computeLuminance();
      return (hi + 0.05) / (lo + 0.05);
    }

    final a = ratio(start);
    final b = ratio(end);
    return a < b ? a : b;
  }

  const black = Color(0xFF000000);
  const white = Color(0xFFFFFFFF);
  return worst(black) >= worst(white) ? black : white;
}

/// Heading above a group of rows (settings, chat list sections).
class YapSectionHeader extends StatelessWidget {
  const YapSectionHeader({super.key, required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final style = Theme.of(context).textTheme.labelMedium
        ?.copyWith(fontWeight: FontWeight.w600, color: c.textMuted);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        YapSpace.lg,
        YapSpace.xl,
        YapSpace.lg,
        YapSpace.sm,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(header: true, child: Text(title, style: style)),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A settings row. Tappable rows go at least 56dp tall.
class YapSettingsTile extends StatelessWidget {
  const YapSettingsTile({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.trailing,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    return ListTile(
      minTileHeight: 56,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: YapSpace.lg,
        vertical: YapSpace.xs,
      ),
      leading: icon == null
          ? null
          : Icon(icon, size: 22, color: c.textMuted),
      title: Text(
        title,
        style: theme.textTheme.bodyLarge?.copyWith(color: c.text),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: theme.textTheme.bodySmall?.copyWith(color: c.textMuted),
            ),
      trailing: trailing ??
          (onTap == null
              ? null
              : Icon(Icons.chevron_right, size: 22, color: c.textMuted)),
      onTap: onTap,
    );
  }
}

/// A settings row with a switch. The whole row is the tap target.
class YapSwitchTile extends StatelessWidget {
  const YapSwitchTile({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    return SwitchListTile(
      minTileHeight: 56,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: YapSpace.lg,
        vertical: YapSpace.xs,
      ),
      secondary: icon == null
          ? null
          : Icon(icon, size: 22, color: c.textMuted),
      title: Text(
        title,
        style: theme.textTheme.bodyLarge?.copyWith(color: c.text),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              style: theme.textTheme.bodySmall?.copyWith(color: c.textMuted),
            ),
      value: value,
      onChanged: onChanged,
    );
  }
}

/// Small vector scenes for empty states. Drawn with shapes and the theme's colours, not images,
/// so they follow the palette and the brightness.
enum YapScene {
  /// Two speech bubbles: no conversations yet.
  chats,

  /// A quiet wave of soft lines: nothing to show.
  quiet,

  /// A shield with a keyhole: the secure path, for example linking a device.
  secure,
}

/// Shown where a list has nothing in it. Say what will appear here and how to start. Give an
/// [icon] or a [scene]; the scene is a small drawn picture and is preferred for whole screens.
class YapEmptyState extends StatelessWidget {
  const YapEmptyState({
    super.key,
    this.icon,
    this.scene,
    required this.title,
    required this.message,
    this.action,
  }) : assert(icon != null || scene != null, 'Give an icon or a scene.');

  final IconData? icon;
  final YapScene? scene;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(YapSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (scene != null)
                SizedBox(
                  width: 132,
                  height: 96,
                  child: RepaintBoundary(
                    child: ExcludeSemantics(
                      child: CustomPaint(
                        painter: _ScenePainter(scene!, c),
                        isComplex: false,
                      ),
                    ),
                  ),
                )
              else
                Icon(icon, size: 48, color: c.textMuted),
              const SizedBox(height: YapSpace.lg),
              Text(
                title,
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: YapSpace.sm),
              Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(color: c.textMuted),
                textAlign: TextAlign.center,
              ),
              if (action != null) ...[
                const SizedBox(height: YapSpace.xl),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ScenePainter extends CustomPainter {
  _ScenePainter(this.scene, this.colors);

  final YapScene scene;
  final YapColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    // Drawn on a 132 by 96 grid and scaled to the box.
    canvas.scale(size.width / 132, size.height / 96);
    final soft = Paint()..color = colors.accentSoft;
    final line = Paint()..color = colors.accent;
    final muted = Paint()..color = colors.border.withValues(alpha: 0.6);
    final rrect = Radius.circular(14);

    switch (scene) {
      case YapScene.chats:
        canvas.drawRRect(
          RRect.fromRectAndRadius(const Rect.fromLTWH(14, 16, 74, 34), rrect),
          muted,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(const Rect.fromLTWH(44, 48, 74, 34), rrect),
          soft,
        );
        canvas.drawCircle(const Offset(100, 34), 5, line);
        canvas.drawCircle(const Offset(84, 65), 3, line);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            const Rect.fromLTWH(60, 58, 36, 10),
            const Radius.circular(5),
          ),
          line,
        );
      case YapScene.quiet:
        for (var i = 0; i < 3; i++) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(24, 22.0 + i * 22, 84 - i * 14.0, 10),
              const Radius.circular(5),
            ),
            i == 1 ? line : muted,
          );
        }
      case YapScene.secure:
        final shield = Path()
          ..moveTo(66, 12)
          ..lineTo(100, 24)
          ..lineTo(100, 48)
          ..quadraticBezierTo(100, 74, 66, 86)
          ..quadraticBezierTo(32, 74, 32, 48)
          ..lineTo(32, 24)
          ..close();
        canvas.drawPath(shield, soft);
        canvas.drawCircle(const Offset(66, 46), 8, line);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            const Rect.fromLTWH(63, 50, 6, 14),
            const Radius.circular(3),
          ),
          line,
        );
    }
  }

  @override
  bool shouldRepaint(_ScenePainter old) =>
      old.scene != scene || old.colors != colors;
}

/// Surface with a hairline border. Give a tap handler to make it a button-like card.
class YapCard extends StatelessWidget {
  const YapCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(YapSpace.lg),
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final content = Padding(padding: padding, child: child);
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: YapRadius.cardRadius,
        side: BorderSide(color: c.divider),
      ),
      child: onTap == null
          ? content
          : YapPressable(
              onTap: onTap,
              borderRadius: YapRadius.cardRadius,
              minHeight: 0,
              child: content,
            ),
    );
  }
}

/// Chat bubble shell: shape and colours only. The message logic lives in the chat screen.
/// Your own bubbles carry the bubble gradient; others sit flat on the raised surface. Text inside
/// inherits the bubble's on-colour through [DefaultTextStyle].
class YapBubble extends StatelessWidget {
  const YapBubble({
    super.key,
    required this.child,
    required this.mine,
    this.position = BubblePosition.single,
    this.padding = const EdgeInsets.fromLTRB(14, 10, 14, 10),
  });

  final Widget child;

  /// Own messages sit on the right, on the gradient. Others sit on the left, on the raised surface.
  final bool mine;

  /// Where this bubble sits in its run of messages (corners and tail).
  final BubblePosition position;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final fg = mine ? colors.onBubbleMine : colors.onBubbleTheirs;
    return DefaultTextStyle.merge(
      style: TextStyle(color: fg),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: mine ? null : colors.bubbleTheirs,
          gradient: mine ? colors.bubbleGradient : null,
          borderRadius: BubbleCluster.radii(mine: mine, position: position),
        ),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Small rounded label, for counts ("3"), states ("Read") or tags.
class PillBadge extends StatelessWidget {
  const PillBadge({
    super.key,
    required this.label,
    this.background,
    this.foreground,
  });

  final String label;
  final Color? background;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: YapSpace.sm,
        vertical: YapSpace.xxs + 1,
      ),
      decoration: BoxDecoration(
        color: background ?? colors.accent,
        borderRadius: BorderRadius.circular(YapRadius.pill),
      ),
      child: Text(
        label,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: foreground ?? colors.onAccent,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}
