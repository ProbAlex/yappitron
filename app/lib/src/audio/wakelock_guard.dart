// Reference-counted wrapper around WakelockPlus so concurrent owners (such as an active
// LiveKit call and a voice-note recorder) cannot disable the screen wakelock while another
// owner still holds it.

import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

class WakelockGuard {
  WakelockGuard._();

  static int _refs = 0;
  static bool _enabled = false;
  static Future<void> _queue = Future<void>.value();

  @visibleForTesting
  static Future<void> Function() enablePlatform = WakelockPlus.enable;

  @visibleForTesting
  static Future<void> Function() disablePlatform = WakelockPlus.disable;

  @visibleForTesting
  static int get debugRefCount => _refs;

  @visibleForTesting
  static void debugReset() {
    _refs = 0;
    _enabled = false;
    _queue = Future<void>.value();
    enablePlatform = WakelockPlus.enable;
    disablePlatform = WakelockPlus.disable;
  }

  static Future<void> _sync() {
    _queue = _queue.then((_) async {
      final want = _refs > 0;
      if (want == _enabled) return;
      try {
        if (want) {
          await enablePlatform();
          _enabled = true;
        } else {
          await disablePlatform();
          _enabled = false;
        }
      } catch (_) {
        // Best effort: platform may not support wakelock (e.g. unit tests or headless desktop).
      }
    });
    return _queue;
  }

  /// Acquires one wakelock reference, enabling the platform wakelock while count > 0.
  static Future<void> acquire() {
    _refs++;
    return _sync();
  }

  /// Releases one wakelock reference, disabling the platform wakelock when count returns to 0.
  static Future<void> release() {
    if (_refs <= 0) return Future<void>.value();
    _refs--;
    return _sync();
  }
}
