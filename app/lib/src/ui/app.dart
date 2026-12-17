import 'package:material_ui/material_ui.dart';

import '../state/app_state.dart';
import '../state/settings.dart';
import 'auth_screen.dart';
import 'home_screen.dart';
import 'link_screen.dart';
import 'receipts/receipt_lifecycle.dart';
import 'settings/app_lock.dart';
import 'theme/theme.dart';

// Built once: the root rebuilds on every settings change and every typing frame.
final _lightTheme = yapTheme(Brightness.light);
final _darkTheme = yapTheme(Brightness.dark);

class YapRoot extends StatelessWidget {
  const YapRoot({super.key, required this.app, this.startupError});

  final YapApp? app;
  final Object? startupError;

  @override
  Widget build(BuildContext context) {
    final a = app;
    if (a == null) {
      return MaterialApp(
        title: 'Yappitron',
        debugShowCheckedModeBanner: false,
        theme: _lightTheme,
        darkTheme: _darkTheme,
        home: _StartupFailure(error: startupError),
      );
    }
    return ListenableBuilder(
      listenable: a,
      builder: (context, _) => MaterialApp(
        title: 'Yappitron',
        debugShowCheckedModeBanner: false,
        themeMode: switch (a.settings.theme) {
          ThemePreference.system => ThemeMode.system,
          ThemePreference.light => ThemeMode.light,
          ThemePreference.dark => ThemeMode.dark,
        },
        theme: _lightTheme,
        darkTheme: _darkTheme,
        // Text size and reduced motion apply to the whole app, pushed pages included. The app's
        // own scale multiplies the system one. The lock sits above the navigator, so it covers
        // every page.
        builder: (context, child) {
          final mq = MediaQuery.of(context);
          return MediaQuery(
            data: mq.copyWith(
              textScaler: TextScaler.linear(
                mq.textScaler.scale(1) * a.settings.textScale,
              ),
              disableAnimations:
                  mq.disableAnimations || a.settings.reduceMotion,
            ),
            child: AppLockGate(
              app: a,
              child: ReceiptLifecycle(
                app: a,
                child: child ?? const SizedBox.shrink(),
              ),
            ),
          );
        },
        home: ListenableBuilder(
          listenable: a,
          builder: (context, _) => switch (a.phase) {
            Phase.booting => const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            ),
            Phase.signedOut => AuthScreen(app: a),
            Phase.awaitingApproval => LinkScreen(app: a),
            Phase.signedIn => HomeScreen(app: a),
          },
        ),
      ),
    );
  }
}

class _StartupFailure extends StatelessWidget {
  const _StartupFailure({this.error});
  final Object? error;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 48),
            const SizedBox(height: 16),
            Text(
              'Yappitron could not start',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text('$error', textAlign: TextAlign.center),
          ],
        ),
      ),
    ),
  );
}
