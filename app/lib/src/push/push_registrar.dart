// The platform registrar for this build. Chosen at compile time: the web one in a browser, the
// io one (Firebase on iOS and Android, a no-op elsewhere and in tests), and the stub otherwise.
// Firebase is imported only by push_registrar_io.dart, and that file loads it lazily.

export 'push_base.dart';
export 'push_registrar_stub.dart'
    if (dart.library.io) 'push_registrar_io.dart'
    if (dart.library.js_interop) 'push_registrar_web.dart';
