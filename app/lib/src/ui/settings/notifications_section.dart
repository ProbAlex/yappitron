// The Notifications page of settings: a switch for this device, a status line, and the switch that
// adds the sender's name to a notification. Shown only where pushes can work here.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../platform/native_media.dart';
import '../../state/app_state.dart';
import '../strings/notifications.dart';
import 'settings_group.dart';
import 'settings_widgets.dart';

class NotificationsSection extends StatefulWidget {
  const NotificationsSection({super.key, required this.app, this.largeTitle});
  final YapApp app;
  final String? largeTitle;

  @override
  State<NotificationsSection> createState() => _NotificationsSectionState();
}

class _NotificationsSectionState extends State<NotificationsSection>
    with WidgetsBindingObserver {
  bool _busy = false;
  late Listenable _listenable = _merge(widget.app);

  static Listenable _merge(YapApp app) =>
      Listenable.merge([app.rootChanges, app.chatListChanges, app.device]);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // The server config is loaded at sign-in; ask again only if that did not happen. The permission
    // can change in the browser or OS at any time, so it is read on every open.
    unawaited(widget.app.push.configLoaded ? widget.app.pushRefreshPermission() : widget.app.pushRefresh());
  }

  @override
  void didUpdateWidget(NotificationsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) _listenable = _merge(widget.app);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(widget.app.pushRefreshPermission());
    }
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
    } catch (_) {
      // Platform errors can include subscription details. Only show the generic failure.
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
      listenable: _listenable,
      builder: (context, _) {
        final status = app.pushStatus;
        if (status == PushStatus.hidden) {
          if (widget.largeTitle != null) {
            return SettingsList(largeTitle: widget.largeTitle, children: const []);
          }
          return const SizedBox.shrink();
        }
        return SettingsList(
          largeTitle: widget.largeTitle,
          children: [
            SettingsGroup(
              footer: NotificationsStrings.privacyNote,
              children: [
                SettingsSwitchRow(
                  title: NotificationsStrings.onHereTitle,
                  subtitle: _statusText(status),
                  icon: Icons.notifications_outlined,
                  value: status == PushStatus.on,
                  onChanged: _busy || status == PushStatus.notSetUp ? null : _toggle,
                ),
                if (status == PushStatus.blocked && NativeMedia.isSupported)
                  SettingsRow(
                    title: NotificationsStrings.openSettings,
                    icon: Icons.settings_outlined,
                    onTap: () => unawaited(NativeMedia.openAppSettings()),
                  ),
                SettingsSwitchRow(
                  title: NotificationsStrings.showSenderTitle,
                  subtitle: NotificationsStrings.showSenderHelp,
                  icon: Icons.person_outline,
                  value: app.settings.notifyShowSender,
                  onChanged: (v) => app.updateSettings((x) => x.notifyShowSender = v),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
