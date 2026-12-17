// One person's picture in a call: their camera, their shared screen, or their initial.

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:material_ui/material_ui.dart';

import '../strings/calls.dart';
import '../theme/theme.dart';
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
    final states = [
      if (isScreen) CallText.sharing,
      if (!isScreen && video != null) CallText.cameraOnState,
      micOn ? CallText.micOn : CallText.micOff,
      if (speaking) CallText.speaking,
      if (decryptFailed) CallText.cannotDecrypt,
    ];
    final label = isScreen ? '$name, ${CallText.screenTileLabel}' : name;
    return Semantics(
      label: '$label, ${states.join(', ')}',
      child: AnimatedContainer(
        duration: YapMotion.duration(context, YapMotion.fast),
        decoration: BoxDecoration(
          color: colors.surfaceRaised,
          borderRadius: YapRadius.cardRadius,
          border: Border.all(color: speaking ? colors.accent : colors.canvas, width: speaking ? 3 : 0),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (video != null)
              lk.VideoTrackRenderer(
                video!,
                fit: isScreen ? lk.VideoViewFit.contain : lk.VideoViewFit.cover,
                mirrorMode: isLocal && !isScreen ? lk.VideoViewMirrorMode.mirror : lk.VideoViewMirrorMode.off,
                key: ValueKey(video!.mediaStreamTrack.id),
              )
            else
              Center(child: YapAvatar(name: name, size: YapAvatar.large, semanticLabel: name)),
            if (showName)
              Positioned(
                left: YapSpace.sm,
                bottom: YapSpace.sm,
                child: _Chip(
                  children: [
                    if (!micOn && !isScreen) Icon(Icons.mic_off, size: 14, color: colors.text),
                    Flexible(child: Text(name, overflow: TextOverflow.ellipsis, style: TextStyle(color: colors.text, fontSize: 13))),
                  ],
                ),
              ),
            if (decryptFailed)
              Positioned(
                right: YapSpace.sm,
                top: YapSpace.sm,
                child: _Chip(children: [
                  Icon(Icons.warning_amber_rounded, size: 14, color: colors.warning),
                  const SizedBox(width: 4),
                  Text(CallText.cannotDecrypt, style: TextStyle(color: colors.text, fontSize: 12)),
                ]),
              ),
          ],
        ),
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
      padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm, vertical: YapSpace.xxs),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.all(Radius.circular(YapRadius.pill)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}
