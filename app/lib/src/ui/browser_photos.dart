// Asking the browser for photos. On the web the file dialog offers the photo library on iPhone
// because it accepts images (HEIC and HEIF included); the native apps use their own picker.
// Web-only code is in browser_photos_web.dart.

export 'browser_photos_stub.dart' if (dart.library.js_interop) 'browser_photos_web.dart';
