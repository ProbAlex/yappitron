import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';

import 'src/config.dart';
import 'src/core/backend.dart';
import 'src/core/secure_context.dart';
import 'src/core/yap_core.dart';
import 'src/data/local_store.dart';
import 'src/state/app_state.dart';
import 'src/ui/app.dart';
import 'src/ui/semantics_gate.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final isDesktop = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows);
  PaintingBinding.instance.imageCache
    ..maximumSize = isDesktop ? 250 : 120
    ..maximumSizeBytes = isDesktop ? (96 << 20) : (48 << 20);
  // Only force the semantics DOM eagerly for automated E2E runs or explicit opt-in; real users
  // activate semantics on demand via OS screen readers / Flutter's web accessibility button.
  if (shouldForceSemantics) {
    SemanticsBinding.instance.ensureSemantics();
  }
  Object? failure;
  YapApp? app;
  try {
    if (!isSecureContext) {
      throw StateError(
          'Yappitron needs a secure connection. Open this site with https:// (plain http:// pages cannot use the browser\'s encryption and key storage).');
    }
    final core = YapCore(await openBackend());
    final store = await PlatformStore.open();
    app = YapApp(core: core, store: store, serverUrl: defaultServerUrl(), deviceLabel: deviceLabel());
  } catch (e) {
    failure = e;
  }
  // Paint frame 1 immediately (splash / cached state) while boot() restores the session in the background.
  runApp(YapRoot(app: app, startupError: failure));
  if (app != null) {
    final instance = app;
    unawaited(
      instance.boot().catchError((Object e, StackTrace st) {
        instance.onBackgroundError?.call(e, st);
      }),
    );
  }
}
