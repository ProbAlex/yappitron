// The call's buttons: microphone, camera, screen share and leave. Each one has a label that a
// screen reader reads, a toggle state where it has one, and a 48 dp target.

import 'package:material_ui/material_ui.dart';

import '../strings/calls.dart';
import '../theme/theme.dart';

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
  });

  final bool micOn;
  final bool cameraOn;
  final bool screenOn;
  final VoidCallback onMic;
  final VoidCallback onCamera;
  final VoidCallback onScreen;
  final VoidCallback onLeave;
  final bool canShareScreen;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: YapSpace.md,
      runSpacing: YapSpace.sm,
      children: [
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
      ],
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
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool active;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final background = danger ? colors.danger : (active ? colors.accent : colors.surfaceRaised);
    final foreground = danger ? colors.onDanger : (active ? colors.onAccent : colors.text);
    // One accessible name: the tooltip is for the mouse only (excluded from semantics).
    return Semantics(
      button: true,
      toggled: danger ? null : active,
      label: label,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: SizedBox(
          width: YapSpace.tapTarget,
          height: YapSpace.tapTarget,
          child: Material(
            color: background,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              customBorder: const CircleBorder(),
              child: Icon(icon, color: foreground, size: 22),
            ),
          ),
        ),
      ),
    );
  }
}
