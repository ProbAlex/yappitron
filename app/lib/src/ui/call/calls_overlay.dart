// The call layer, drawn above the whole app: a ring banner, the call screen (or a small bar while
// the call goes on in the background), and the panel that explains a failed call. It sits above
// the navigator, so every screen can have a call without a route of its own.

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/call_session.dart';
import '../strings/calls.dart';
import '../theme/theme.dart';
import 'call_screen.dart';
import 'incoming_call.dart';

/// The call layer needs an [Overlay] of its own: it sits above the navigator (whose overlay is
/// below it), and tooltips, menus and the like look for the nearest overlay above them. Without one
/// a tooltip throws when the mouse rests on a call button, and the page stops taking clicks.
class CallsOverlay extends StatefulWidget {
  const CallsOverlay({super.key, required this.app, required this.child});

  final YapApp app;
  final Widget child;

  @override
  State<CallsOverlay> createState() => _CallsOverlayState();
}

class _CallsOverlayState extends State<CallsOverlay> {
  late final OverlayEntry _entry = OverlayEntry(
    builder: (context) => _CallLayers(app: widget.app, child: widget.child),
  );

  @override
  void initState() {
    super.initState();
    widget.app.addListener(_onAppChanged);
  }

  @override
  void didUpdateWidget(CallsOverlay old) {
    super.didUpdateWidget(old);
    if (old.app != widget.app) {
      old.app.removeListener(_onAppChanged);
      widget.app.addListener(_onAppChanged);
    }
    // The entry's builder reads the widget and the app state, so a new child or app needs a
    // rebuild of the entry.
    _entry.markNeedsBuild();
  }

  void _onAppChanged() {
    if (!mounted) return;
    // Both are needed: setState makes the Overlay widget rebuild, and markNeedsBuild marks the
    // entry builder dirty. Real-browser call tests showed either one alone can leave the call
    // layer stale (for example a ring or the call screen not painting) when the overlay sits
    // inside MaterialApp.builder.
    setState(() {});
    _entry.markNeedsBuild();
  }

  @override
  void dispose() {
    widget.app.removeListener(_onAppChanged);
    _entry.remove();
    _entry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_entry]);
}

class _CallLayers extends StatelessWidget {
  const _CallLayers({required this.app, required this.child});

  final YapApp app;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final session = app.activeCall;
    final failed = app.calls.failed;
    final ringing = session == null && failed == null
        ? app.conversations.where((c) => c.incomingCall != null).firstOrNull
        : null;
    final title =
        app
            .conversation(
              session?.conversationId ?? failed?.conversationId ?? '',
            )
            ?.title ??
        '';
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (ringing != null)
          _ringPlacement(
            context,
            SafeArea(
              child: IncomingCallBanner(app: app, conversation: ringing),
            ),
          ),
        if (failed != null)
          Positioned.fill(
            child: _FailedPanel(app: app, session: failed),
          ),
        if (session != null && session.screenOpen)
          Positioned.fill(
            // Keyed by the call, so its state (the timer, the controls) survives the ring layer changing.
            child: CallScreen(
              key: ValueKey(session.callId),
              app: app,
              session: session,
              title: title,
            ),
          ),
        if (session != null && !session.screenOpen)
          Positioned(
            left: YapSpace.sm,
            right: YapSpace.sm,
            top: YapSpace.sm,
            child: SafeArea(
              child: _MinimisedBar(app: app, session: session),
            ),
          ),
      ],
    );
  }

  /// A phone gets the ring as a bottom card; a desktop gets a card at the top right. Neither covers
  /// the whole app, and the app under the card stays usable.
  Widget _ringPlacement(BuildContext context, Widget card) {
    if (ScreenClass.of(context) == ScreenClass.compact) {
      return Positioned(
        left: YapSpace.sm,
        right: YapSpace.sm,
        bottom: YapSpace.sm,
        child: card,
      );
    }
    return Positioned(
      top: YapSpace.lg,
      right: YapSpace.lg,
      width: incomingCardWidth,
      child: card,
    );
  }
}

class _MinimisedBar extends StatelessWidget {
  const _MinimisedBar({required this.app, required this.session});

  final YapApp app;
  final CallSession session;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    return Material(
      color: colors.surface,
      elevation: YapElevation.overlay,
      borderRadius: YapRadius.cardRadius,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: YapSpace.md,
          vertical: YapSpace.xs,
        ),
        child: Row(
          children: [
            Icon(Icons.lock_outline, size: 16, color: colors.success),
            const SizedBox(width: YapSpace.sm),
            const Expanded(
              child: Text(CallText.inCall, overflow: TextOverflow.ellipsis),
            ),
            TextButton(
              onPressed: () => app.setCallScreenOpen(true),
              child: const Text(CallText.returnToCall),
            ),
            IconButton(
              tooltip: CallText.leave,
              icon: Icon(Icons.call_end, color: colors.danger),
              onPressed: () => app.leaveCall(),
            ),
          ],
        ),
      ),
    );
  }
}

class _FailedPanel extends StatelessWidget {
  const _FailedPanel({required this.app, required this.session});

  final YapApp app;
  final CallSession session;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    return Material(
      color: colors.canvas,
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(YapSpace.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.call_end, size: 48, color: colors.danger),
                const SizedBox(height: YapSpace.lg),
                Text(
                  session.failure == CallFailure.connect
                      ? CallText.errReach
                      : CallText.errFailedTitle,
                  style: Theme.of(context).textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: YapSpace.sm),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    callFailureText(session.failure),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.textMuted),
                  ),
                ),
                const SizedBox(height: YapSpace.xl),
                FilledButton(
                  onPressed: () => app.dismissFailedCall(),
                  child: const Text(CallText.back),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
