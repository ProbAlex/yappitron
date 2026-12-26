import 'dart:typed_data';

export 'backend_stub.dart'
    if (dart.library.js_interop) 'backend_web.dart'
    if (dart.library.ffi) 'backend_native.dart';

/// Transport to the Rust core: one synchronous function for MLS device state and
/// an async path offloaded to a Web Worker on the browser for heavy/stateless crypto.
abstract interface class CoreBackend {
  Uint8List call(Uint8List request);
  Future<Uint8List> callAsync(Uint8List request);
}
