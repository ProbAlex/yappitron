// The Notifications page of settings: a switch for this device, a status line, and the switch that
// adds the sender's name to a notification. Shown only where pushes can work here.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../strings/notifications.dart';
import '../theme/widgets.dart';
import 'settings_widgets.dart';

class NotificationsSection extends StatefulWidget {
  const NotificationsSection({super.key, required this.app});
  final YapApp app;

  @override
  State<NotificationsSection> createState() => _NotificationsSectionState();
}

class _NotificationsSectionState extends State<NotificationsSection> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // The server config is loaded at sign-in; ask again only if that did not happen. The permission
    // can change in the browser at any time, so it is read on every open.
    unawaited(widget.app.push.configLoaded ? widget.app.pushRefreshPermission() : widget.app.pushRefresh());
  }

  /// Called straight from the switch: enablePush must start before any await here.
  void _toggle(bool on) {
    setState(() => _busy = true);
    unawaited(_run(on));
  }

  Future<void> _run(bool on) async {
    final app = widget.app;
    PushResult result;
    try {
      result = on ? await app.enablePush() : await app.disablePush();
    } catch (e) {
      // A platform error, never a message or a username: say so and leave the switch off.
      debugPrint('push ${on ? 'enable' : 'disable'} failed: ${e.runtimeType}: $e');
      result = PushResult.failed;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    final message = switch (result) {
      PushResult.blocked => NotificationsStrings.blocked,
      PushResult.declined => NotificationsStrings.declined,
      PushResult.failed => NotificationsStrings.failed,
      _ => null,
    };
    if (message != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  static String _statusText(PushStatus status) => switch (status) {
        PushStatus.on => NotificationsStrings.statusOn,
        PushStatus.blocked => NotificationsStrings.statusBlocked,
        PushStatus.notSetUp => NotificationsStrings.statusNotSetUp,
        _ => NotificationsStrings.statusOff,
      };

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final status = app.pushStatus;
        if (status == PushStatus.hidden) return const SizedBox.shrink();
        return SettingsList(
          children: [
            YapSwitchTile(
              title: NotificationsStrings.onHereTitle,
              subtitle: _statusText(status),
              value: status == PushStatus.on,
              onChanged: _busy || status == PushStatus.notSetUp ? null : _toggle,
            ),
            YapSwitchTile(
              title: NotificationsStrings.showSenderTitle,
              subtitle: NotificationsStrings.showSenderHelp,
              value: app.settings.notifyShowSender,
              onChanged: (v) => app.updateSettings((x) => x.notifyShowSender = v),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(NotificationsStrings.privacyNote, style: Theme.of(context).textTheme.bodySmall),
            ),
          ],
        );
      },
    );
  }
}
