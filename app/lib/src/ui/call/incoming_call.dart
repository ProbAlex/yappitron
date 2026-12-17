// The banner for a ring: someone started a call in a chat. Join joins it; Decline only hides it
// on this device.

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../strings/calls.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import 'call_actions.dart';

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
    return Material(
      color: colors.surface,
      elevation: YapElevation.overlay,
      borderRadius: YapRadius.cardRadius,
      child: Padding(
        padding: const EdgeInsets.all(YapSpace.md),
        child: Row(
          children: [
            YapAvatar(name: c.title, size: YapAvatar.medium),
            const SizedBox(width: YapSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '$who ${CallText.ringingTitle}',
                    style: Theme.of(context).textTheme.titleSmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    c.title,
                    style: TextStyle(color: colors.textMuted),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () => app.dismissIncomingCall(c),
              child: const Text(CallText.decline),
            ),
            const SizedBox(width: YapSpace.xs),
            FilledButton(
              onPressed: () =>
                  joinRingingCallFromUi(context, app, c, video: false),
              child: const Text(CallText.join),
            ),
          ],
        ),
      ),
    );
  }
}
