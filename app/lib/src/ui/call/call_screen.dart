// The call itself, on a dark immersive surface: the pictures, the control bar, the header with the
// encryption badge and the call timer. One remote person fills the stage with a self view corner;
// two people split the stage; more people sit in a grid with the self view in the corner; a shared
// screen is large with the others in a strip.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/semantics.dart' show SemanticsBinding;
import 'package:material_ui/material_ui.dart';

import '../../calls/call_media.dart';
import '../../calls/screen_share_support.dart';
import '../../state/app_state.dart';
import '../../state/call_session.dart';
import '../strings/calls.dart';
import '../theme/glass_bar.dart';
import '../theme/theme.dart';
import '../theme/skeleton.dart';
import 'call_controls.dart';
import 'call_picker.dart';
import 'participant_tile.dart';

/// Columns for [count] tiles on a stage: one or two people split the stage (side by side on a wide
/// screen, stacked on a phone), three or four sit in two columns, five or more in three.
int callGridColumns(int count, {required bool wide}) {
  if (count <= 1) return 1;
  if (count == 2) return wide ? 2 : 1;
  if (count <= 4) return 2;
  return 3;
}

/// Rows shorter than this are not squeezed: the grid scrolls at [_scrollRowHeight] instead.
const double _minRowHeight = 160;
const double _scrollRowHeight = 180;

/// Space under the stage for the floating control bar.
const double _barReserve = 96;

/// What the stage shows, decided from the call's state alone (see [callStageFor]).
enum CallStage { connecting, alone, split, grid, shared }

/// The stage for a call: a screen someone shares comes first; then the people in the call. One
/// person alone is the self view; one other person makes a split; more make a grid.
CallStage callStageFor({
  required bool connecting,
  required int remoteCount,
  required bool sharing,
}) {
  if (sharing) return CallStage.shared;
  if (remoteCount == 0) {
    return connecting ? CallStage.connecting : CallStage.alone;
  }
  if (remoteCount == 1) return CallStage.split;
  return CallStage.grid;
}

/// When each call first connected, for the timer. Kept beside the session, which the UI does not own.
final Expando<DateTime> _connectedAt = Expando<DateTime>('callConnectedAt');

class CallScreen extends StatelessWidget {
  const CallScreen({
    super.key,
    required this.app,
    required this.session,
    required this.title,
  });

  final YapApp app;
  final CallSession session;

  /// The chat's name.
  final String title;

  @override
  Widget build(BuildContext context) {
    // A call is always a dark surface, in either app theme. Its ink is the dark palette's.
    return Theme(
      data: yapTheme(Brightness.dark, accent: context.yap.paletteId),
      child: _CallView(app: app, session: session, title: title),
    );
  }
}

class _CallView extends StatefulWidget {
  const _CallView({
    required this.app,
    required this.session,
    required this.title,
  });

  final YapApp app;
  final CallSession session;
  final String title;

  @override
  State<_CallView> createState() => _CallViewState();
}

/// Tests set this to decide whether assistive technology is on. Widget tests always report semantics
/// as enabled, so the auto-hide is tested by turning it off here.
@visibleForTesting
bool? debugAssistiveOverride;

class _CallViewState extends State<_CallView> {
  /// The bar hides after this long with no pointer activity (desktop only).
  static const _hideAfter = Duration(seconds: 4);

  bool _barVisible = true;
  Timer? _hideTimer;

  /// Auto-hide is for a mouse on a desktop. Assistive technology and touch keep the bar in place.
  bool get _autoHide =>
      ScreenClass.of(context) != ScreenClass.compact &&
      !(debugAssistiveOverride ?? _assistiveTech());

  bool _assistiveTech() =>
      SemanticsBinding.instance.semanticsEnabled ||
      MediaQuery.accessibleNavigationOf(context);

  void _reveal() {
    if (!_barVisible) setState(() => _barVisible = true);
    _hideTimer?.cancel();
    _hideTimer = null;
    if (_autoHide) {
      _hideTimer = Timer(_hideAfter, () => setState(() => _barVisible = false));
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final session = widget.session;
    final colors = context.yap;
    final media = session.media;
    final peers = media.peers;
    final local = peers.where((p) => p.isLocal).firstOrNull;
    final remote = [
      for (final p in peers)
        if (!p.isLocal) p,
    ];
    final sharing =
        [
          for (final p in remote)
            if (p.screen != null) p,
        ].firstOrNull ??
        (local?.screen != null ? local : null);
    if (session.state == CallState.connected) {
      _connectedAt[session] ??= DateTime.now();
    }

    return Material(
      color: colors.canvas,
      child: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              top: 64,
              bottom: 0,
              child: MouseRegion(
                onHover: (_) => _reveal(),
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (_) => _reveal(),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      YapSpace.sm,
                      YapSpace.xs,
                      YapSpace.sm,
                      _barReserve,
                    ),
                    child: _stage(
                      context,
                      local: local,
                      remote: remote,
                      sharing: sharing,
                      all: peers,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: _Header(
                app: app,
                title: widget.title,
                since: _connectedAt[session],
                reconnecting: session.reconnecting,
              ),
            ),
            Positioned(
              left: YapSpace.md,
              right: YapSpace.md,
              bottom: YapSpace.lg,
              child: Center(
                child: AnimatedOpacity(
                  duration: YapMotion.duration(context, YapMotion.medium),
                  opacity: _barVisible ? 1 : 0,
                  child: IgnorePointer(
                    ignoring: !_barVisible,
                    child: CallControls(
                      micOn: session.mic,
                      cameraOn: session.camera,
                      screenOn: session.screen,
                      onMic: () => app.toggleMic(),
                      onCamera: () => app.toggleCamera(),
                      onScreen: () => app.toggleScreenShare(
                        pickScreen: kIsWeb ? null : pickScreenDialog,
                      ),
                      onLeave: () => app.leaveCall(),
                      canShareScreen: screenShareAvailable,
                    ),
                  ),
                ),
              ),
            ),
            if (_noticeCard(session, app) case final card?)
              Positioned(
                left: YapSpace.lg,
                right: YapSpace.lg,
                top: 72,
                child: card,
              ),
          ],
        ),
      ),
    );
  }

  Widget _stage(
    BuildContext context, {
    required CallPeer? local,
    required List<CallPeer> remote,
    required CallPeer? sharing,
    required List<CallPeer> all,
  }) {
    final stage = callStageFor(
      connecting: widget.session.state == CallState.connecting,
      remoteCount: remote.length,
      sharing: sharing != null,
    );
    switch (stage) {
      case CallStage.shared:
        final others = [
          for (final p in all)
            if (p != sharing) p,
        ];
        return Column(
          children: [
            Expanded(
              child: ParticipantTile(
                name: sharing!.isLocal ? CallText.youLabel : _nameOf(sharing),
                video: sharing.screen!,
                isScreen: true,
                isLocal: sharing.isLocal,
              ),
            ),
            if (others.isNotEmpty) ...[
              const SizedBox(height: YapSpace.sm),
              SizedBox(height: 104, child: _strip(others)),
            ],
          ],
        );
      case CallStage.connecting:
        return const _Connecting();
      case CallStage.alone:
        // Alone in the call: the self view fills the stage, with a line saying why.
        return Column(
          children: [
            if (local != null)
              Expanded(child: _tile(local))
            else
              const Spacer(),
            const SizedBox(height: YapSpace.sm),
            Text(
              CallText.waitingForOthers,
              style: TextStyle(color: context.yap.textMuted),
              textAlign: TextAlign.center,
            ),
          ],
        );
      case CallStage.split:
        // Two people: both pictures get half the stage, stacked on a phone and side by side on a desktop.
        return _grid(context, [?local, ...remote]);
      case CallStage.grid:
        // Three or more: the others in a grid, and my own picture floats over its bottom corner.
        final wide = ScreenClass.of(context) != ScreenClass.compact;
        final dense = all.length >= 5 && !wide;
        final pipW = wide ? 200.0 : (dense ? 96.0 : 120.0);
        final pipH = wide ? 150.0 : (dense ? 128.0 : 160.0);
        return Stack(
          children: [
            _grid(context, remote),
            if (local != null)
              Positioned(
                right: YapSpace.xs,
                bottom: YapSpace.xs,
                width: pipW,
                height: pipH,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: ParticipantTile.radius,
                    boxShadow: [
                      BoxShadow(
                        color: context.yap.canvas.withValues(alpha: 0.6),
                        blurRadius: 12,
                      ),
                    ],
                  ),
                  child: _tile(local),
                ),
              ),
          ],
        );
    }
  }

  /// What went wrong on the call, in plain words. A refused microphone and a refused camera get a
  /// card with Retry. The state layer has no camera-only failure, so an unknown failure with the
  /// camera off is shown as a refused camera.
  Widget? _noticeCard(CallSession session, YapApp app) {
    final notice = session.notice;
    if (notice == null) return null;
    if (notice == CallFailure.noMicrophone) {
      return _PermissionCard(
        title: CallText.errMicDeniedTitle,
        body: CallText.errMicDenied,
        onRetry: () => app.toggleMic(),
      );
    }
    if (notice == CallFailure.unknown && !session.camera) {
      return _PermissionCard(
        title: CallText.errCameraDeniedTitle,
        body: CallText.errCameraDenied,
        onRetry: () => app.toggleCamera(),
      );
    }
    return _PermissionCard(body: callFailureText(notice));
  }

  Widget _tile(CallPeer p) => ParticipantTile(
    name: p.isLocal ? CallText.youLabel : _nameOf(p),
    video: p.camera,
    isLocal: p.isLocal,
    micOn: p.micOn,
    speaking: p.speaking,
    decryptFailed: p.decryptFailed,
  );

  Widget _strip(List<CallPeer> peers) => ListView(
    scrollDirection: Axis.horizontal,
    children: [
      for (final p in peers)
        SizedBox(
          width: 150,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: YapSpace.xxs),
            child: _tile(p),
          ),
        ),
    ],
  );

  /// The tiles in rows. A row is shared out evenly; when the rows are too short to be useful the
  /// grid scrolls, and every tile stays in the tree (no lazy list), so a screen reader sees them all.
  Widget _grid(BuildContext context, List<CallPeer> peers) {
    final wide = ScreenClass.of(context) != ScreenClass.compact;
    final cols = callGridColumns(peers.length, wide: wide);
    final rowCount = (peers.length / cols).ceil();
    return LayoutBuilder(
      builder: (context, constraints) {
        final fits = constraints.maxHeight / rowCount >= _minRowHeight;
        final rows = [
          for (var i = 0; i < peers.length; i += cols)
            _row(peers.sublist(i, math.min(i + cols, peers.length)), cols),
        ];
        if (fits) {
          return Column(
            children: [for (final row in rows) Expanded(child: row)],
          );
        }
        return SingleChildScrollView(
          child: Column(
            children: [
              for (final row in rows)
                SizedBox(height: _scrollRowHeight, child: row),
            ],
          ),
        );
      },
    );
  }

  Widget _row(List<CallPeer> chunk, int cols) => Row(
    children: [
      for (var i = 0; i < cols; i++)
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(YapSpace.xxs + 2),
            child: i < chunk.length ? _tile(chunk[i]) : const SizedBox.shrink(),
          ),
        ),
    ],
  );

  String _nameOf(CallPeer p) =>
      widget.app.callNameFor(widget.session.callId, p.identity) ??
      CallText.participant;
}

/// The top bar: minimise, the chat name, the encryption badge, and the call timer.
class _Header extends StatelessWidget {
  const _Header({
    required this.app,
    required this.title,
    required this.since,
    required this.reconnecting,
  });

  final YapApp app;
  final String title;
  final DateTime? since;
  final bool reconnecting;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    return GlassBar(
      blur: 12,
      opacity: 0.6,
      bottomHairline: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          YapSpace.xs,
          YapSpace.xs,
          YapSpace.lg,
          YapSpace.xs,
        ),
        child: Row(
          children: [
            IconButton(
              tooltip: CallText.minimise,
              icon: const Icon(Icons.keyboard_arrow_down),
              onPressed: () => app.setCallScreenOpen(false),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (reconnecting)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        CallText.reconnecting,
                        style: TextStyle(color: colors.warning, fontSize: 12),
                      ),
                    )
                  else
                    Row(
                      children: [
                        Icon(
                          Icons.lock_outline,
                          size: 13,
                          color: colors.success,
                        ),
                        const SizedBox(width: YapSpace.xxs),
                        Flexible(
                          child: Text(
                            CallText.encrypted,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.success,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            if (since != null) _CallTimer(since: since!),
          ],
        ),
      ),
    );
  }
}

/// Counts up from [since] (mm:ss, or h:mm:ss after an hour).
class _CallTimer extends StatefulWidget {
  const _CallTimer({required this.since});
  final DateTime since;

  @override
  State<_CallTimer> createState() => _CallTimerState();
}

class _CallTimerState extends State<_CallTimer> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = DateTime.now().difference(widget.since);
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return ExcludeSemantics(
      child: Text(
        h > 0 ? '$h:$m:$s' : '$m:$s',
        style: TextStyle(
          color: context.yap.text,
          fontSize: 14,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

/// Shown while the call connects: a calm placeholder, and a plain line.
class _Connecting extends StatelessWidget {
  const _Connecting();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.yap.surfaceRaised,
              borderRadius: ParticipantTile.radius,
              border: Border.all(color: context.yap.divider),
            ),
            child: Center(
              child: YapSkeleton(
                width: 120,
                height: 120,
                radius: BorderRadius.all(Radius.circular(60)),
              ),
            ),
          ),
        ),
        const SizedBox(height: YapSpace.sm),
        Text(
          CallText.connecting,
          style: TextStyle(color: context.yap.textMuted),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

/// A plain explanation, with a Retry button when there is something to retry (a refused permission).
class _PermissionCard extends StatelessWidget {
  const _PermissionCard({this.title, required this.body, this.onRetry});

  final String? title;
  final String body;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(YapSpace.md),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: YapRadius.cardRadius,
          border: Border.all(color: colors.warning),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null) ...[
              Text(title!, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: YapSpace.xs),
            ],
            Text(body, style: TextStyle(color: colors.warning)),
            if (onRetry != null) ...[
              const SizedBox(height: YapSpace.sm),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: onRetry,
                  child: const Text(CallText.retry),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
