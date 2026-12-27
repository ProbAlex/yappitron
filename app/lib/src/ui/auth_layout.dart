import 'package:material_ui/material_ui.dart';

import 'strings/auth.dart';
import 'theme/ghost_bubble.dart';
import 'theme/theme.dart';

/// Width of the single card on desktop and web. Phones use the full width minus the gutter.
const double authCardMaxWidth = 420;

/// The page every sign-in style screen sits on: a full-width column on phones, and a centred
/// card at most [authCardMaxWidth] wide from the medium breakpoint up.
class AuthFrame extends StatelessWidget {
  const AuthFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final wide = ScreenClass.of(context) != ScreenClass.compact;
    final c = context.yap;
    final content = wide
        ? DecoratedBox(
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: YapRadius.cardRadius,
              border: Border.all(color: c.divider),
            ),
            child: Padding(
              padding: const EdgeInsets.all(YapSpace.xl),
              child: child,
            ),
          )
        : child;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: wide ? YapSpace.xl : YapSpace.gutter,
              vertical: wide ? YapSpace.xl : YapSpace.md,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: authCardMaxWidth),
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}

/// Brand mark at the top of the auth screens: a gradient tile with a speech mark, the wordmark and
/// the tagline. No network assets.
class YapWordmark extends StatelessWidget {
  const YapWordmark({super.key, this.tagline});

  /// Shown under the wordmark when set.
  final String? tagline;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Container(
            width: 52,
            height: 52,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              gradient: c.bubbleGradient,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: c.glow.withValues(alpha: 0.24),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Icon(Icons.forum_outlined, size: 26, color: c.onBubbleMine),
          ),
        ),
        const SizedBox(height: YapSpace.sm),
        Text(
          'Yappitron',
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        if (tagline != null) ...[
          const SizedBox(height: YapSpace.xs),
          Text(
            tagline!,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: c.textMuted),
          ),
        ],
      ],
    );
  }
}

/// A small ghost bubble that types [line] once and settles. It is decoration: it is left out of
/// the accessibility tree, and with reduced motion it shows the finished line at once, with no
/// glow and no caret. Once it has settled it draws a still bubble, so no loop keeps running.
class AuthGhostDemo extends StatefulWidget {
  const AuthGhostDemo({super.key, this.line = AuthStrings.demoLine});

  final String line;

  /// Hide the decorative demo on short viewports or large text scales so inputs stay above the fold.
  static bool shouldShow(BuildContext context) =>
      MediaQuery.sizeOf(context).height >= 680 &&
      MediaQuery.textScalerOf(context).scale(1) <= 1.35;

  @override
  State<AuthGhostDemo> createState() => _AuthGhostDemoState();
}

class _AuthGhostDemoState extends State<AuthGhostDemo> with SingleTickerProviderStateMixin {
  late final AnimationController _type = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started || !AuthGhostDemo.shouldShow(context)) return;
    _started = true;
    if (YapMotion.reduced(context)) {
      _type.value = 1;
    } else {
      _type.forward();
    }
  }

  @override
  void dispose() {
    _type.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!AuthGhostDemo.shouldShow(context)) return const SizedBox.shrink();
    final c = context.yap;
    final reduced = YapMotion.reduced(context);
    return ExcludeSemantics(
      child: Align(
        alignment: Alignment.center,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: AnimatedBuilder(
            animation: _type,
            builder: (context, _) {
              final count = (widget.line.length * _type.value).round().clamp(0, widget.line.length);
              final text = widget.line.substring(0, count);
              if (reduced || _type.isCompleted) {
                return _StillBubble(text: widget.line, colors: c);
              }
              return GhostBubble(text: text, caret: true, semanticsLabel: '');
            },
          ),
        ),
      ),
    );
  }
}

/// The finished demo line: the ghost bubble's look with nothing moving.
class _StillBubble extends StatelessWidget {
  const _StillBubble({required this.text, required this.colors});

  final String text;
  final YapColors colors;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.accent.withAlpha(0x1A),
        borderRadius: BorderRadius.circular(YapRadius.bubble),
        border: Border.all(color: colors.accent.withAlpha(0x52)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        child: Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: colors.text)),
      ),
    );
  }
}

/// A message that says what went wrong, with an icon so colour is not the only signal.
/// Announced to screen readers when it appears.
class InlineError extends StatelessWidget {
  const InlineError({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: ExcludeSemantics(
              child: Icon(Icons.error_outline, size: 18, color: c.danger),
            ),
          ),
          const SizedBox(width: YapSpace.sm),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: c.danger),
            ),
          ),
        ],
      ),
    );
  }
}

/// A neutral banner for a notice that is not an error (for example "Password changed").
class NoticeBanner extends StatelessWidget {
  const NoticeBanner({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(YapSpace.md),
        decoration: BoxDecoration(
          color: c.surfaceRaised,
          borderRadius: BorderRadius.circular(YapRadius.sm),
        ),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ),
    );
  }
}

/// Length hint under a new password. Plain words and a bar; the bar is decorative.
class PasswordLengthHint extends StatelessWidget {
  const PasswordLengthHint({super.key, required this.length});

  static const int minLength = 10;

  /// Number of characters typed so far.
  final int length;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final style = Theme.of(context).textTheme.bodySmall;
    final short = length < minLength;
    final text = length == 0
        ? AuthStrings.passwordNeedsMore
        : short
        ? AuthStrings.passwordCharactersLeft(minLength - length)
        : AuthStrings.passwordLongEnough;
    final progress = (length / minLength).clamp(0.0, 1.0);
    return Semantics(
      label: text,
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(YapRadius.pill),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 4,
                backgroundColor: c.divider,
                color: short ? c.textMuted : c.accent,
              ),
            ),
            const SizedBox(height: YapSpace.xs),
            Text(text, style: style),
          ],
        ),
      ),
    );
  }
}
