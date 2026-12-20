// A new device of this account is waiting to be approved. Shown at the top of the chat list.

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../link_screen.dart';
import '../strings/home.dart';
import '../theme/theme.dart';

class NewDeviceBanner extends StatelessWidget {
  const NewDeviceBanner({super.key, required this.app, required this.link});
  final YapApp app;
  final PendingLink link;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        YapSpace.md,
        YapSpace.sm,
        YapSpace.md,
        0,
      ),
      child: Card(
        color: colors.accentSoft,
        child: ListTile(
          leading: Icon(Icons.devices_other, color: colors.onAccentSoft),
          title: Text(
            HomeStrings.newDevice(link.name),
            style: TextStyle(color: colors.onAccentSoft),
          ),
          subtitle: Text(
            HomeStrings.newDeviceSubtitle,
            style: TextStyle(color: colors.onAccentSoft),
          ),
          trailing: FilledButton(
            onPressed: () => showApprovalDialog(context, app, link),
            child: const Text(HomeStrings.review),
          ),
        ),
      ),
    );
  }
}
