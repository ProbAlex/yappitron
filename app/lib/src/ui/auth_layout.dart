import 'package:material_ui/material_ui.dart';

import 'strings/auth.dart';
import 'theme/theme.dart';

/// Width of the single card on desktop and web. Phones use the full width minus the gutter.
const double authCardMaxWidth = 440;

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
              vertical: YapSpace.xl,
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

/// Brand mark at the top of the auth screens: an icon tile and the wordmark. No network assets.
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
            width: 56,
            height: 56,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c.accent,
              borderRadius: BorderRadius.circular(YapRadius.md),
            ),
            child: Icon(Icons.forum_outlined, size: 30, color: c.onAccent),
          ),
        ),
        const SizedBox(height: YapSpace.lg),
        Text(
          'Yappitron',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge,
        ),
        if (tagline != null) ...[
          const SizedBox(height: YapSpace.sm),
          Text(
            tagline!,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ],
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
