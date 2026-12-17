// The browser's photo encoder on the web, and none on the native apps (which keep their own path,
// see photo_plan.dart). Web-only code lives in photo_encoder_web.dart.

export 'photo_encoder_stub.dart' if (dart.library.js_interop) 'photo_encoder_web.dart';
