import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// Whether this browser can capture a screen. Desktop browsers can. Phone browsers (Android Chrome,
/// iOS Safari) have no `getDisplayMedia`, so the call screen leaves the button out there instead of
/// offering one that fails.
bool get screenShareAvailable {
  final navigator = web.window.navigator as JSObject;
  if (!navigator.has('mediaDevices')) return false;
  final devices = navigator['mediaDevices'];
  return devices.isA<JSObject>() &&
      (devices as JSObject).has('getDisplayMedia');
}
