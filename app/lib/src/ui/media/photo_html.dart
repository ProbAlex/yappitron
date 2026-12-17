// A photo shown by the browser's own image element, for formats the Flutter renderer cannot decode
// but the browser can (HEIC and AVIF on newer browsers, very large JPEGs). Web only: see
// photo_html_web.dart. The native apps decode everything Flutter draws, so they have no fallback.

export 'photo_html_stub.dart' if (dart.library.js_interop) 'photo_html_web.dart';
