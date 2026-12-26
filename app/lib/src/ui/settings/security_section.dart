// Security: the PIN and when it applies, the app switcher and screenshots (this device only),
// the recovery key, linked devices and signing out.

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/settings_device.dart';
import '../devices_screen.dart';
import '../link_screen.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import 'settings_group.dart';
import 'settings_widgets.dart';

/// Readable waits: "30 seconds", "2 minutes", "1 hour".
String describeWait(Duration d) {
  final s = d.inSeconds;
  if (s < 60) return '$s seconds';
  if (s < 3600) return '${(s / 60).ceil()} minutes';
  return '${(s / 3600).ceil()} hours';
}

class SecuritySection extends StatefulWidget {
  const SecuritySection({super.key, required this.app, this.largeTitle});
  final YapApp app;
  final String? largeTitle;

  @override
  State<SecuritySection> createState() => _SecuritySectionState();
}

class _SecuritySectionState extends State<SecuritySection> {
  late Listenable _listenable = _merge(widget.app);

  static Listenable _merge(YapApp app) =>
      Listenable.merge([app.rootChanges, app.chatListChanges, app.device]);

  YapApp get app => widget.app;
  DeviceSettings get device => app.device;

  @override
  void didUpdateWidget(SecuritySection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) _listenable = _merge(widget.app);
  }

  Future<void> _setPin(BuildContext context) async {
    final pin = await showDialog<String>(context: context, builder: (_) => const _NewPinDialog());
    if (pin == null) return;
    await device.setPin(pin);
  }

  Future<void> _turnOffPin(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _CheckPinDialog(device: device, title: SettingsStrings.pinTurnOffTitle, body: SettingsStrings.pinTurnOffBody),
    );
    if (ok == true) await device.removePin();
  }

  Future<void> _changePin(BuildContext context) async {
    final checked = await showDialog<bool>(
      context: context,
      builder: (_) => _CheckPinDialog(device: device, title: SettingsStrings.changePin, body: SettingsStrings.pinTurnOffBody),
    );
    if (checked != true || !context.mounted) return;
    await _setPin(context);
  }

  Future<void> _newRecoveryKey(BuildContext context) async {
    final ok = await confirmDialog(
      context,
      title: SettingsStrings.recoveryConfirmTitle,
      body: SettingsStrings.recoveryConfirmBody,
      action: SettingsStrings.recoveryAction,
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    try {
      await app.createNewRecoveryKey();
      if (context.mounted && app.recoveryKeyToShow != null) {
        await showRecoveryKeyDialog(context, app, app.recoveryKeyToShow!);
      }
    } on ApiException catch (e) {
      if (context.mounted) settingsSnack(context, e.message);
    }
  }

  Future<void> _signOut(BuildContext context) async {
    final ok = await confirmDialog(
      context,
      title: SettingsStrings.signOutConfirmTitle,
      body: SettingsStrings.signOutConfirmBody,
      action: SettingsStrings.signOutAction,
    );
    if (!ok) return;
    await app.logout();
    if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        return SettingsList(largeTitle: widget.largeTitle, children: [
          SettingsGroup(
            children: [
              SettingsSwitchRow(
                title: SettingsStrings.lockTitle,
                subtitle: SettingsStrings.lockHelp,
                icon: Icons.pin_outlined,
                value: device.hasPin,
                onChanged: (on) => on ? _setPin(context) : _turnOffPin(context),
              ),
              if (device.hasPin) ...[
                SettingsRow(
                  title: SettingsStrings.changePin,
                  icon: Icons.password_outlined,
                  onTap: () => _changePin(context),
                ),
                ChoiceTile<LockTimeout>(
                  title: SettingsStrings.lockTimeoutTitle,
                  subtitle: SettingsStrings.lockTimeoutHelp,
                  icon: Icons.timer_outlined,
                  value: device.lockTimeout,
                  options: const [
                    ChoiceOption(LockTimeout.immediately, SettingsStrings.lockNow),
                    ChoiceOption(LockTimeout.oneMinute, SettingsStrings.lock1),
                    ChoiceOption(LockTimeout.fiveMinutes, SettingsStrings.lock5),
                    ChoiceOption(LockTimeout.fifteenMinutes, SettingsStrings.lock15),
                  ],
                  onChanged: (v) => device.setLockTimeout(v),
                ),
              ],
            ],
          ),
          SettingsGroup(
            children: [
              SettingsSwitchRow(
                title: SettingsStrings.hideSwitcherTitle,
                subtitle: SettingsStrings.hideSwitcherHelp,
                icon: Icons.web_asset_outlined,
                value: device.hideInSwitcher,
                onChanged: (v) => device.setHideInSwitcher(v),
              ),
              if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
                SettingsSwitchRow(
                  title: SettingsStrings.noCaptureTitle,
                  subtitle: SettingsStrings.noCaptureHelp,
                  icon: Icons.screenshot_monitor_outlined,
                  value: device.blockScreenshots,
                  onChanged: (v) => device.setBlockScreenshots(v),
                ),
            ],
          ),
          SettingsGroup(
            header: SettingsStrings.recoveryTitle,
            children: [
              SettingsRow(
                title: SettingsStrings.recoveryAction,
                subtitle: SettingsStrings.recoveryHelp,
                icon: Icons.key_outlined,
                onTap: () => _newRecoveryKey(context),
              ),
              SettingsRow(
                title: SettingsStrings.devicesTitle,
                subtitle: SettingsStrings.devicesHelp,
                icon: Icons.devices_outlined,
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DevicesScreen(app: app))),
              ),
            ],
          ),
          SettingsGroup(
            destructive: true,
            footer: SettingsStrings.signOutHelp,
            children: [
              SettingsRow(
                title: SettingsStrings.signOutTitle,
                icon: Icons.logout,
                destructive: true,
                onTap: () => _signOut(context),
              ),
            ],
          ),
        ]);
      },
    );
  }
}

/// Asks for a new PIN twice. Returns the PIN, or null when cancelled.
class _NewPinDialog extends StatefulWidget {
  const _NewPinDialog();

  @override
  State<_NewPinDialog> createState() => _NewPinDialogState();
}

class _NewPinDialogState extends State<_NewPinDialog> {
  final _pin = TextEditingController();
  final _again = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    _again.dispose();
    super.dispose();
  }

  void _submit() {
    if (!PinGuard.isValidPin(_pin.text)) {
      setState(() => _error = SettingsStrings.pinInvalid);
      return;
    }
    if (_pin.text != _again.text) {
      setState(() => _error = SettingsStrings.pinMismatch);
      return;
    }
    Navigator.pop(context, _pin.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text(SettingsStrings.pinDialogTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(SettingsStrings.pinDialogBody),
          const SizedBox(height: YapSpace.lg),
          TextField(
            controller: _pin,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 12,
            decoration: const InputDecoration(labelText: SettingsStrings.pinLabel),
          ),
          TextField(
            controller: _again,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 12,
            decoration: const InputDecoration(labelText: SettingsStrings.pinConfirmLabel),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: YapSpace.sm),
              child: Text(_error!, style: TextStyle(color: context.yap.danger)),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text(SettingsStrings.cancel)),
        FilledButton(onPressed: _submit, child: const Text(SettingsStrings.save)),
      ],
    );
  }
}

/// Asks for the current PIN. Returns true when it is right.
class _CheckPinDialog extends StatefulWidget {
  const _CheckPinDialog({required this.device, required this.title, required this.body});
  final DeviceSettings device;
  final String title;
  final String body;

  @override
  State<_CheckPinDialog> createState() => _CheckPinDialogState();
}

class _CheckPinDialogState extends State<_CheckPinDialog> {
  final _pin = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final check = await widget.device.pinGuard.enter(_pin.text);
    if (!mounted) return;
    switch (check.result) {
      case PinResult.correct:
        Navigator.pop(context, true);
      case PinResult.wrong:
        setState(() => _error = check.wait > Duration.zero
            ? SettingsStrings.pinWait(describeWait(check.wait))
            : SettingsStrings.pinWrong);
      case PinResult.waiting:
        setState(() => _error = SettingsStrings.pinWait(describeWait(check.wait)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.body),
          const SizedBox(height: YapSpace.lg),
          TextField(
            controller: _pin,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 12,
            decoration: const InputDecoration(labelText: SettingsStrings.pinLabel),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: YapSpace.sm),
              child: Text(_error!, style: TextStyle(color: context.yap.danger)),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text(SettingsStrings.cancel)),
        FilledButton(onPressed: _submit, child: const Text(SettingsStrings.continueAction)),
      ],
    );
  }
}
