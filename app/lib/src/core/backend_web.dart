// Web: the Rust core is a WebAssembly module (crates/yap-wasm) loaded by web/yap_boot.js, which
// exposes `yapCall`, `yapCallAsync` (Web Worker backed), and a `yapReady` promise on the page.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'backend.dart';

@JS('yapCall')
external JSUint8Array _yapCall(JSUint8Array request);

@JS('yapCallAsync')
external JSPromise<JSUint8Array> _yapCallAsync(JSUint8Array request);

class WebBackend implements CoreBackend {
  @override
  Uint8List call(Uint8List request) => _yapCall(request.toJS).toDart;

  @override
  Future<Uint8List> callAsync(Uint8List request) async {
    final fn = globalContext.getProperty<JSAny?>('yapCallAsync'.toJS);
    if (fn != null) {
      return (await _yapCallAsync(request.toJS).toDart).toDart;
    }
    return call(request);
  }
}

Future<CoreBackend> openBackend() async {
  // yap_boot.js attaches globalThis.yapReady before injecting flutter_bootstrap.js,
  // but defensively wait up to 10s in case a host page loads scripts out of order.
  var ready = globalContext.getProperty<JSAny?>('yapReady'.toJS);
  if (ready == null) {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (ready == null && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      ready = globalContext.getProperty<JSAny?>('yapReady'.toJS);
    }
  }
  if (ready == null) {
    throw StateError('The crypto core did not load (yapReady missing).');
  }
  await (ready as JSPromise).toDart;
  return WebBackend();
}
