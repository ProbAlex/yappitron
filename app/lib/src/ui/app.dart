import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../state/app_state.dart';
import '../state/settings.dart';
import 'auth_layout.dart';
import 'auth_screen.dart';
import 'call/calls_overlay.dart';
import 'call/call_picker.dart';
import 'home_screen.dart';
import 'push_open.dart';
import 'link_screen.dart';
import 'receipts/receipt_lifecycle.dart';
import 'settings/app_lock.dart';
import 'strings/auth.dart';
import 'theme/theme.dart';
import 'theme/haptics.dart';
import 'theme/widgets.dart';
import 'web_history.dart';

/// The Flutter theme mode for the person's theme preference. The settings screen only changes
/// `app.settings.theme`; the app follows it.
ThemeMode themeModeFor(ThemePreference preference) => switch (preference) {
  ThemePreference.system => ThemeMode.system,
  ThemePreference.light => ThemeMode.light,
  ThemePreference.dark => ThemeMode.dark,
};

class YapRoot extends StatefulWidget {
  const YapRoot({super.key, required this.app, this.startupError});

  final YapApp? app;
  final Object? startupError;

  @override
  State<YapRoot> createState() => _YapRootState();
}

class _YapRootState extends State<YapRoot> with WidgetsBindingObserver {
  Phase? _lastPhase;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    initWebBackHandler(_onWebBack);
    _lastPhase = widget.app?.phase;
    widget.app?.rootChanges.addListener(_onRootChanged);
  }

  bool _onWebBack() {
    final nav = yapNavigatorKey.currentState;
    if (nav != null && nav.canPop()) {
      FocusManager.instance.primaryFocus?.unfocus();
      resetWebViewport();
      nav.pop();
      return true;
    }
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      final app = widget.app;
      if (app != null) {
        unawaited(app.flushPendingSaves().catchError((Object _) {}));
      }
    }
  }

  @override
  void didUpdateWidget(YapRoot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) {
      oldWidget.app?.rootChanges.removeListener(_onRootChanged);
      _lastPhase = widget.app?.phase;
      widget.app?.rootChanges.addListener(_onRootChanged);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.app?.rootChanges.removeListener(_onRootChanged);
    super.dispose();
  }

  void _onRootChanged() {
    final phase = widget.app?.phase;
    if (phase != _lastPhase) {
      _lastPhase = phase;
      // Clear any pushed routes (ChatScreen, SettingsScreen, DevicesScreen) when leaving signedIn
      // so they never stay stacked above AuthScreen or LinkScreen.
      if (phase == Phase.signedOut || phase == Phase.awaitingApproval) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          yapNavigatorKey.currentState?.popUntil((r) => r.isFirst);
        });
      }
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return _root(widget.app);
  }

  Widget _root(YapApp? app) {
    // Haptics follow the setting (shared-file edit: keeps Haptics.enabled in step with the switch).
    if (app != null) Haptics.enabled = app.settings.haptics;
    return MaterialApp(
      title: 'Yappitron',
      debugShowCheckedModeBanner: false,
      navigatorKey: yapNavigatorKey,
      themeMode: themeModeFor(app?.settings.theme ?? ThemePreference.system),
      // The accent palette comes from settings and changes live. yapThemeFor caches each theme.
      theme: yapThemeFor(Brightness.light, app?.settings.accent),
      darkTheme: yapThemeFor(Brightness.dark, app?.settings.accent),
      // Text size and reduced motion apply to the whole app, pushed pages included. The app's own
      // scale multiplies the system one. The lock sits above the navigator, so it covers every page,
      // the call layer included.
      builder: app == null
          ? null
          : (context, child) {
              final mq = MediaQuery.of(context);
              return MediaQuery(
                data: mq.copyWith(
                  textScaler: TextScaler.linear(
                    mq.textScaler.scale(1) * app.settings.textScale,
                  ),
                  disableAnimations:
                      mq.disableAnimations || app.settings.reduceMotion,
                ),
                child: YapAvatarsScope(
                  listenable: app.avatarChanges,
                  bytesFor: app.avatarBytesFor,
                  child: AppLockGate(
                    app: app,
                    child: ReceiptLifecycle(
                      app: app,
                      child: CallsOverlay(
                        app: app,
                        child: PushOpenHandler(
                          app: app,
                          child: child ?? const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
      home: app == null
          ? _StartupFailure(error: widget.startupError)
          : switch (app.phase) {
              Phase.booting => const _Splash(),
              Phase.signedOut => AuthScreen(app: app),
              Phase.awaitingApproval => LinkScreen(app: app),
              Phase.signedIn => HomeScreen(app: app),
            },
    );
  }
}

/// Shown while the app opens its local state.
class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const YapWordmark(),
              const SizedBox(height: YapSpace.xl),
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: context.yap.accent,
                  semanticsLabel: AuthStrings.starting,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shown when the app could not start. Says what to do, and keeps the technical detail below.
class _StartupFailure extends StatelessWidget {
  const _StartupFailure({this.error});
  final Object? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    return AuthFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const YapWordmark(),
          const SizedBox(height: YapSpace.xl),
          Icon(Icons.error_outline, size: 40, color: c.danger),
          const SizedBox(height: YapSpace.lg),
          Semantics(
            header: true,
            child: Text(
              AuthStrings.startupFailed,
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall,
            ),
          ),
          const SizedBox(height: YapSpace.sm),
          Text(
            AuthStrings.startupHelp,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
          if (error != null) ...[
            const SizedBox(height: YapSpace.lg),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(YapSpace.md),
              decoration: BoxDecoration(
                color: c.surfaceRaised,
                borderRadius: BorderRadius.circular(YapRadius.sm),
              ),
              child: SelectableText('$error', style: theme.textTheme.bodySmall),
            ),
          ],
        ],
      ),
    );
  }
}
