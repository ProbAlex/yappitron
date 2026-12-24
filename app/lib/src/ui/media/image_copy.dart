// Copying a photo to the clipboard as an image. Web only, where the browser's clipboard takes
// images (see image_copy_web.dart). Elsewhere the Copy button is not shown.

export 'image_copy_stub.dart' if (dart.library.js_interop) 'image_copy_web.dart';
