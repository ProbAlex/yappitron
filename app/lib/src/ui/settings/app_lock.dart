// The app lock: a PIN screen over the whole app once it is locked, and a blank cover in the app
// switcher. Installed once, above the navigator (see ui/app.dart), so pushed pages are covered too.

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/settings_device.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import 'security_section.dart' show describeWait;
import '../strings/home.dart';

class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.app, required this.child});
  final YapApp app;
  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  /// When the app last left the foreground (null while it is in front).
  DateTime? _leftAt;
  bool _locked = false;
  bool _covered = false;

  DeviceSettings get device => widget.app.device;

  static bool get _mobile =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    device.addListener(_changed);
    // A cold start into a signed-in app asks for the PIN straight away.
    _locked = widget.app.phase == Phase.signedIn && device.hasPin;
    widget.app.addListener(_changed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    device.removeListener(_changed);
    widget.app.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    // Signing out (or in) never leaves a lock behind: the PIN belongs to the signed-in session.
    if (widget.app.phase != Phase.signedIn && _locked) _locked = false;
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        final left = _leftAt;
        _leftAt = null;
        var lock = _locked;
        if (left != null && device.hasPin && DateTime.now().difference(left) >= device.lockTimeout.after) {
          lock = true;
        }
        setState(() {
          _covered = false;
          _locked = lock;
        });
      case AppLifecycleState.inactive:
        // Phones and tablets show the app switcher while the app is inactive. Desktop windows go
        // inactive on focus changes (and while a file dialog is open): nothing is hidden there.
        if (_mobile && device.hideInSwitcher) setState(() => _covered = true);
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _leftAt ??= DateTime.now();
        if (device.hideInSwitcher) setState(() => _covered = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lock = _locked && widget.app.phase == Phase.signedIn && device.hasPin;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (lock)
          _LockScreen(
            app: widget.app,
            onUnlocked: () => setState(() => _locked = false),
          ),
        if (_covered) const _Cover(),
      ],
    );
  }
}

/// What the app switcher shows instead of the chats.
class _Cover extends StatelessWidget {
  const _Cover();

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.yap.canvas,
      child: Center(
        child: Text(HomeStrings.appName, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: context.yap.textMuted)),
      ),
    );
  }
}

class _LockScreen extends StatefulWidget {
  const _LockScreen({required this.app, required this.onUnlocked});
  final YapApp app;
  final VoidCallback onUnlocked;

  @override
  State<_LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<_LockScreen> {
  final _pin = TextEditingController();
  String? _message;
  bool _busy = false;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (_busy) return;
    if (!PinGuard.isValidPin(_pin.text)) {
      setState(() => _message = SettingsStrings.pinInvalid);
      return;
    }
    setState(() => _busy = true);
    final check = await widget.app.device.pinGuard.enter(_pin.text);
    if (!mounted) return;
    switch (check.result) {
      case PinResult.correct:
        _pin.clear();
        widget.onUnlocked();
      case PinResult.wrong:
        setState(() {
          _busy = false;
          _pin.clear();
          _message = check.wait > Duration.zero ? SettingsStrings.pinWait(describeWait(check.wait)) : SettingsStrings.pinWrong;
        });
      case PinResult.waiting:
        setState(() {
          _busy = false;
          _pin.clear();
          _message = SettingsStrings.pinWait(describeWait(check.wait));
        });
    }
  }

  Future<void> _signOut() async {
    await widget.app.device.removePin();
    await widget.app.logout();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Material gives the text fields an ancestor: this sits above the navigator, outside any page.
    return Material(
      color: context.yap.canvas,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(YapSpace.xl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.lock_outline, size: 48, color: context.yap.textMuted),
                const SizedBox(height: YapSpace.lg),
                Text(SettingsStrings.lockEnterPin, style: theme.textTheme.titleMedium, textAlign: TextAlign.center),
                const SizedBox(height: YapSpace.lg),
                TextField(
                  controller: _pin,
                  autofocus: true,
                  obscureText: true,
                  enabled: !_busy,
                  keyboardType: TextInputType.number,
                  maxLength: 12,
                  textAlign: TextAlign.center,
                  decoration: const InputDecoration(labelText: SettingsStrings.pinLabel),
                  onSubmitted: (_) => _unlock(),
                ),
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.only(top: YapSpace.sm),
                    child: Text(_message!, textAlign: TextAlign.center, style: TextStyle(color: context.yap.danger)),
                  ),
                const SizedBox(height: YapSpace.lg),
                FilledButton(onPressed: _busy ? null : _unlock, child: const Text(SettingsStrings.unlock)),
                const SizedBox(height: YapSpace.lg),
                Text(SettingsStrings.lockSignOutHelp, textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                TextButton(onPressed: _signOut, child: const Text(SettingsStrings.lockSignOut)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
