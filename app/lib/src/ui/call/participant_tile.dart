// One person's picture in a call: their camera, their shared screen, or their initial. A speaker
// gets an accent ring that glows while they talk (a static ring when motion is reduced).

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
    final states = [
      if (isScreen) CallText.sharing,
      if (!isScreen && video != null) CallText.cameraOnState,
      micOn ? CallText.micOn : CallText.micOff,
      if (speaking) CallText.speaking,
      if (decryptFailed) CallText.cannotDecrypt,
    ];
    final label = isScreen ? '$name, ${CallText.screenTileLabel}' : name;
    final tile = AnimatedContainer(
      duration: YapMotion.duration(context, YapMotion.fast),
      decoration: BoxDecoration(
        color: colors.surfaceRaised,
        borderRadius: radius,
        border: Border.all(
          color: speaking ? colors.accent : colors.divider,
          width: speaking ? 2.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (video != null)
            lk.VideoTrackRenderer(
              video!,
              fit: isScreen ? lk.VideoViewFit.contain : lk.VideoViewFit.cover,
              mirrorMode: isLocal && !isScreen
                  ? lk.VideoViewMirrorMode.mirror
                  : lk.VideoViewMirrorMode.off,
              key: ValueKey(video!.mediaStreamTrack.id),
            )
          else
            Center(
              child: YapAvatar(
                name: name,
                size: YapAvatar.xl,
                semanticLabel: name,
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
      child: LiveGlow(
        // The glow is the live part; a reduced-motion user keeps the static accent ring above.
        active: speaking && !still,
        circle: false,
        borderRadius: radius,
        color: colors.glow,
        spread: 12,
        child: tile,
      ),
    );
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
