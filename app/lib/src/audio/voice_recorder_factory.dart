// Picks the recorder for this platform. Native code is only compiled into the VM and native builds
// (dart.library.io), browser code only into web builds; the stub is never used in practice.
export 'voice_recorder_stub.dart'
    if (dart.library.io) 'voice_recorder_native.dart'
    if (dart.library.js_interop) 'voice_recorder_web.dart';
