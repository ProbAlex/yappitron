// The card for a ring: someone started a call in a chat. Accept joins it; Decline only hides it
// on this device. On a phone it rises from the bottom; on a desktop it is a card at the top right,
// so it never covers the whole app.

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../strings/calls.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import 'call_actions.dart';

/// The width of the card on a desktop.
const double incomingCardWidth = 380;

class IncomingCallBanner extends StatelessWidget {
  const IncomingCallBanner({
    super.key,
    required this.app,
    required this.conversation,
  });

  final YapApp app;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final ring = c.incomingCall!;
    final colors = context.yap;
    final who = ring.from.isEmpty ? CallText.someone : ring.from;
    final group = c.title != ring.from && c.title.isNotEmpty;
    return Material(
      color: colors.surface,
      elevation: YapElevation.overlay,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(YapRadius.sheet),
        side: BorderSide(color: colors.divider),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          YapSpace.lg,
          YapSpace.xl,
          YapSpace.lg,
          YapSpace.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _RingingAvatar(name: who, showPhoto: ring.from.isNotEmpty),
            const SizedBox(height: YapSpace.md),
            Text(
              '${CallText.incomingFrom} $who',
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: YapSpace.xxs),
            Text(
              group
                  ? '${ring.video ? CallText.videoCallTitle : CallText.voiceCallTitle} · ${c.title}'
                  : (ring.video ? CallText.videoCallTitle : CallText.voiceCallTitle),
              style: TextStyle(color: colors.textMuted),
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: YapSpace.xl),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => app.dismissIncomingCall(c),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.danger,
                      side: BorderSide(color: colors.danger, width: 1.5),
                      minimumSize: const Size.fromHeight(
                        YapSpace.tapTarget + 4,
                      ),
                    ),
                    child: const Text(CallText.decline),
                  ),
                ),
                const SizedBox(width: YapSpace.sm),
                Expanded(
                  child: FilledButton(
                    onPressed: () =>
                        joinRingingCallFromUi(context, app, c, video: ring.video),
                    style: FilledButton.styleFrom(
                      backgroundColor: colors.success,
                      foregroundColor: colors.onSuccess,
                      minimumSize: const Size.fromHeight(
                        YapSpace.tapTarget + 4,
                      ),
                    ),
                    child: const Text(CallText.accept),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The caller's avatar inside a ring that pulses while the phone rings. With reduced motion the
/// ring is still, and the avatar is the only thing on screen that does not move.
class _RingingAvatar extends StatefulWidget {
  const _RingingAvatar({required this.name, this.showPhoto = true});
  final String name;
  final bool showPhoto;

  @override
  State<_RingingAvatar> createState() => _RingingAvatarState();
}

class _RingingAvatarState extends State<_RingingAvatar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: YapMotion.breath,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (YapMotion.reduced(context)) {
      _pulse.stop();
      _pulse.value = 0;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final still = YapMotion.reduced(context);
    const size = YapAvatar.large;
    return SizedBox(
      width: size * 1.5,
      height: size * 1.5,
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (context, _) {
          final t = still ? 0.0 : Curves.easeOut.transform(_pulse.value);
          return Stack(
            alignment: Alignment.center,
            children: [
              if (!still)
                Opacity(
                  opacity: (1 - t) * 0.6,
                  child: Container(
                    width: size + 24 * t,
                    height: size + 24 * t,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: colors.success, width: 2),
                    ),
                  ),
                ),
              Container(
                width: size + 8,
                height: size + 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: colors.success, width: 2),
                ),
                alignment: Alignment.center,
                child: YapAvatar(
                  name: widget.name,
                  size: size,
                  semanticLabel: widget.name,
                  showPhoto: widget.showPhoto,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
