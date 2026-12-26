// The call's control bar: a floating pill of round buttons. A button that is on is filled, one
// that is off is an outline. Each one has a label that a screen reader reads, a toggle state where
// it has one, and a 48 dp target. Leave is the red end button.

import 'package:material_ui/material_ui.dart';

import '../strings/calls.dart';
import '../theme/haptics.dart';
import '../theme/theme.dart';

const String _speakerOnLabel = 'Turn on speaker';
const String _speakerOffLabel = 'Switch to earpiece';
const String _flipCameraLabel = 'Flip camera';

class CallControls extends StatelessWidget {
  const CallControls({
    super.key,
    required this.micOn,
    required this.cameraOn,
    required this.screenOn,
    required this.onMic,
    required this.onCamera,
    required this.onScreen,
    required this.onLeave,
    this.canShareScreen = true,
    this.speakerOn = false,
    this.onSpeaker,
    this.canFlipCamera = false,
    this.onFlipCamera,
  });

  final bool micOn;
  final bool cameraOn;
  final bool screenOn;
  final VoidCallback onMic;
  final VoidCallback onCamera;
  final VoidCallback onScreen;
  final VoidCallback onLeave;
  final bool canShareScreen;
  final bool speakerOn;
  final VoidCallback? onSpeaker;
  final bool canFlipCamera;
  final VoidCallback? onFlipCamera;

  @override
  Widget build(BuildContext context) {
    final showSpeaker = onSpeaker != null;
    final showFlip = canFlipCamera && onFlipCamera != null;
    final buttons = <Widget>[
      _CallButton(
        icon: micOn ? Icons.mic : Icons.mic_off,
        label: micOn ? CallText.mute : CallText.unmute,
        onPressed: onMic,
        active: micOn,
      ),
      _CallButton(
        icon: cameraOn ? Icons.videocam : Icons.videocam_off,
        label: cameraOn ? CallText.cameraOff : CallText.cameraOn,
        onPressed: onCamera,
        active: cameraOn,
      ),
      if (showFlip)
        _CallButton(
          icon: Icons.flip_camera_ios,
          label: _flipCameraLabel,
          onPressed: onFlipCamera!,
          isToggle: false,
        ),
      if (showSpeaker)
        _CallButton(
          icon: speakerOn ? Icons.volume_up : Icons.phone_in_talk,
          label: speakerOn ? _speakerOffLabel : _speakerOnLabel,
          onPressed: onSpeaker!,
          active: speakerOn,
        ),
      if (canShareScreen)
        _CallButton(
          icon: screenOn ? Icons.stop_screen_share : Icons.screen_share,
          label: screenOn ? CallText.stopSharing : CallText.shareScreen,
          onPressed: onScreen,
          active: screenOn,
        ),
      _CallButton(
        icon: Icons.call_end,
        label: CallText.leave,
        onPressed: onLeave,
        danger: true,
      ),
    ];
    final compact = buttons.length >= 5;
    final gap = compact ? YapSpace.sm : YapSpace.md;
    final hPad = compact ? YapSpace.sm + 4 : YapSpace.md;
    final colors = context.yap;
    return ClipRRect(
      borderRadius: const BorderRadius.all(Radius.circular(YapRadius.pill)),
      child: DecoratedBox(
        decoration: BoxDecoration(color: colors.surface.withValues(alpha: 0.76)),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: hPad,
              vertical: YapSpace.sm,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < buttons.length; i++) ...[
                  if (i > 0) SizedBox(width: gap),
                  buttons[i],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CallButton extends StatelessWidget {
  const _CallButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.active = false,
    this.danger = false,
    this.isToggle = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool active;
  final bool danger;
  final bool isToggle;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final Color background;
    final Color foreground;
    final BorderSide side;
    if (danger) {
      background = colors.danger;
      foreground = colors.onDanger;
      side = BorderSide.none;
    } else if (active) {
      background = colors.accent;
      foreground = colors.onAccent;
      side = BorderSide.none;
    } else {
      background = Colors.transparent;
      foreground = colors.text;
      side = BorderSide(color: colors.border, width: 1.5);
    }
    // One accessible name: the tooltip is for the mouse only (excluded from semantics).
    return Semantics(
      button: true,
      toggled: danger || !isToggle ? null : active,
      label: label,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: SizedBox(
          width: YapSpace.tapTarget,
          height: YapSpace.tapTarget,
          child: Material(
            color: background,
            shape: CircleBorder(side: side),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                if (!danger) Haptics.tick();
                onPressed();
              },
              customBorder: const CircleBorder(),
              child: Icon(icon, color: foreground, size: 22),
            ),
          ),
        ),
      ),
    );
  }
}
