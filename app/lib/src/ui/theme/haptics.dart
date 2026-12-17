import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'haptics_vibrate_stub.dart'
    if (dart.library.js_interop) 'haptics_vibrate_web.dart';

/// Haptic feedback for taps, long-presses, sends and record starts.
///
/// Native apps use the platform's haptics. The web uses `navigator.vibrate`, where the browser
/// has it (Android Chrome and Firefox). iPhone web has no such API, so there these calls do
/// nothing and the visual feedback carries the moment.
///
/// [enabled] mirrors `AppSettings.haptics`; the app sets it when settings change.
abstract final class Haptics {
  static bool enabled = true;

  /// A light tick: long-press starts, selection changes.
  static void tick() => _fire(HapticFeedback.selectionClick, 8);

  /// A confirmed choice: a menu item, a toggle, a record start.
  static void select() => _fire(HapticFeedback.selectionClick, 14);

  /// A firmer tap: a message sent.
  static void impact() => _fire(HapticFeedback.mediumImpact, 18);

  static void _fire(Future<void> Function() native, int webMs) {
    if (!enabled) return;
    if (kIsWeb) {
      vibrateWeb(webMs);
      return;
    }
    native();
  }
}
