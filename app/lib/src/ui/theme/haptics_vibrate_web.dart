import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// Calls `navigator.vibrate(ms)` where the browser has it. Returns false when it does not
/// (iPhone web, desktop browsers), so callers can fall back to something visual.
bool vibrateWeb(int ms) {
  final navigator = web.window.navigator as JSObject;
  if (!navigator.hasProperty('vibrate'.toJS).toDart) return false;
  navigator.callMethod<JSAny?>('vibrate'.toJS, ms.toJS);
  return true;
}
