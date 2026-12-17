// Exposes window.spike to Playwright (web builds only). Every call returns a Promise.
// join(url, token, keyHex) | leave() | setCamera(bool) | setMic(bool)
// setScreenShare(bool) | installKey(keyHex, index, switchSender) | stats() -> JSON string
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'call_controller.dart';

void installSpikeBridge(CallController c) {
  final api = JSObject();

  api.setProperty(
    'join'.toJS,
    ((JSString url, JSString token, JSString key) {
      return c.join(url.toDart, token.toDart, key.toDart).then((_) => 'ok'.toJS).toJS;
    }).toJS,
  );
  api.setProperty('leave'.toJS, (() => c.leave().then((_) => 'ok'.toJS).toJS).toJS);
  api.setProperty('setCamera'.toJS, ((JSBoolean on) => c.setCamera(on.toDart).then((_) => 'ok'.toJS).toJS).toJS);
  api.setProperty('setMic'.toJS, ((JSBoolean on) => c.setMic(on.toDart).then((_) => 'ok'.toJS).toJS).toJS);
  api.setProperty(
    'setScreenShare'.toJS,
    ((JSBoolean on) => c.setScreenShare(on.toDart).then((_) => 'ok'.toJS).toJS).toJS,
  );
  api.setProperty(
    'installKey'.toJS,
    ((JSString key, JSNumber index, JSBoolean switchSender) {
      return c
          .installKey(key.toDart, index.toDartInt, switchSender: switchSender.toDart)
          .then((_) => 'ok'.toJS)
          .toJS;
    }).toJS,
  );
  api.setProperty(
    'stats'.toJS,
    (() => c.stats().then((m) => jsonEncode(m).toJS).toJS).toJS,
  );
  web.window.setProperty('spike'.toJS, api);
}
