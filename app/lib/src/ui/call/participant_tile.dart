// One person's picture in a call: their camera, their shared screen, or their initial. A speaker
// gets an accent ring that glows while they talk (a static ring when motion is reduced). Video
// tiles keep the ring opacity-only, never a shadow over the video.

import 'dart:math' as math;

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:material_ui/material_ui.dart';

import '../strings/calls.dart';
import '../theme/theme.dart';
import '../theme/live_glow.dart';
import '../theme/widgets.dart';

class ParticipantTile extends StatelessWidget {
  const ParticipantTile({
    super.key,
    required this.name,
    this.avatarUsername,
    this.showPhoto = true,
    this.video,
    this.isScreen = false,
    this.isLocal = false,
    this.micOn = false,
    this.speaking = false,
    this.decryptFailed = false,
    this.showName = true,
  });

  /// The corner radius of every tile.
  static const BorderRadius radius = BorderRadius.all(Radius.circular(22));

  /// Shown under the picture and read out by screen readers.
  final String name;

  /// Account username used to look up the profile photo when different from [name].
  final String? avatarUsername;

  /// Whether to render a profile photo from [YapAvatarsScope].
  final bool showPhoto;

  /// The camera or the shared screen, when on.
  final lk.VideoTrack? video;

  /// A shared screen (shown with contain, not crop).
  final bool isScreen;
  final bool isLocal;
  final bool micOn;
  final bool speaking;
  final bool decryptFailed;
  final bool showName;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final still = YapMotion.reduced(context);
    final hasVideo = video != null;
    final states = [
      if (isScreen) CallText.sharing,
      if (!isScreen && hasVideo) CallText.cameraOnState,
      micOn ? CallText.micOn : CallText.micOff,
      if (speaking) CallText.speaking,
      if (decryptFailed) CallText.cannotDecrypt,
    ];
    final label = isScreen ? '$name, ${CallText.screenTileLabel}' : name;
    final tile = Container(
      decoration: BoxDecoration(
        color: colors.surfaceRaised,
        borderRadius: radius,
        border: Border.all(
          color: speaking ? colors.accent : colors.divider,
          width: 1.5,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasVideo)
            RepaintBoundary(
              // Keyed by the tile, not the track: LiveKit updates the same renderer when the
              // camera track changes instead of recreating the video element.
              child: lk.VideoTrackRenderer(
                video!,
                fit: isScreen ? lk.VideoViewFit.contain : lk.VideoViewFit.cover,
                mirrorMode: isLocal && !isScreen
                    ? lk.VideoViewMirrorMode.mirror
                    : lk.VideoViewMirrorMode.off,
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final avatarSize = math
                    .min(
                      YapAvatar.xl,
                      math.min(constraints.maxWidth, constraints.maxHeight) *
                          0.48,
                    )
                    .clamp(32.0, YapAvatar.xl);
                return Center(
                  child: YapAvatar(
                    name: avatarUsername ?? name,
                    size: avatarSize,
                    semanticLabel: name,
                    showPhoto: showPhoto,
                  ),
                );
              },
            ),
          if (speaking && hasVideo)
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: _SpeakingRing(animate: !still),
                ),
              ),
            ),
          if (showName)
            Positioned(
              left: YapSpace.sm,
              bottom: YapSpace.sm,
              right: YapSpace.sm,
              child: Align(
                alignment: Alignment.bottomLeft,
                child: ExcludeSemantics(
                  child: _Chip(
                    children: [
                      if (!micOn && !isScreen) ...[
                        Icon(Icons.mic_off, size: 14, color: colors.danger),
                        const SizedBox(width: YapSpace.xxs),
                      ],
                      Flexible(
                        child: Text(
                          name,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.text,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (decryptFailed)
            Positioned(
              right: YapSpace.sm,
              top: YapSpace.sm,
              child: ExcludeSemantics(
                child: _Chip(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 14,
                      color: colors.warning,
                    ),
                    const SizedBox(width: YapSpace.xxs),
                    Flexible(
                      child: Text(
                        CallText.cannotDecrypt,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: colors.text, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    return Semantics(
      label: '$label, ${states.join(', ')}',
      child: hasVideo
          // No shadow animation over video: the opacity-only ring is the live cue.
          ? tile
          : LiveGlow(
              // The glow is the live part; a reduced-motion user keeps the static accent ring.
              active: speaking && !still,
              circle: false,
              borderRadius: radius,
              color: colors.glow,
              spread: 8,
              child: tile,
            ),
    );
  }
}

/// An accent ring that fades in and out over a video tile. It changes only opacity, so the video
/// surface underneath is not re-rasterized or shadowed.
class _SpeakingRing extends StatefulWidget {
  const _SpeakingRing({required this.animate});
  final bool animate;

  @override
  State<_SpeakingRing> createState() => _SpeakingRingState();
}

class _SpeakingRingState extends State<_SpeakingRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: YapMotion.breath,
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _fade,
    curve: Curves.easeInOut,
  );
  late final Animation<double> _opacity = Tween<double>(
    begin: 0.45,
    end: 1.0,
  ).animate(_curve);

  @override
  void initState() {
    super.initState();
    if (widget.animate) _fade.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_SpeakingRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate) {
      if (!_fade.isAnimating) _fade.repeat(reverse: true);
    } else {
      _fade.stop();
      _fade.value = 0.5;
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final ring = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: ParticipantTile.radius,
        border: Border.all(color: colors.glow, width: 2.5),
      ),
    );
    if (!widget.animate) return ring;
    return FadeTransition(opacity: _opacity, child: ring);
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    return Container(
      constraints: const BoxConstraints(maxWidth: 220),
      padding: const EdgeInsets.symmetric(
        horizontal: YapSpace.sm,
        vertical: YapSpace.xxs + 1,
      ),
      decoration: BoxDecoration(
        color: colors.canvas.withValues(alpha: 0.72),
        borderRadius: const BorderRadius.all(Radius.circular(YapRadius.pill)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}
