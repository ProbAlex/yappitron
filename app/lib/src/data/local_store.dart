export 'local_store_base.dart';
export 'local_store_stub.dart'
    if (dart.library.js_interop) 'local_store_web.dart'
    if (dart.library.io) 'local_store_io.dart';
