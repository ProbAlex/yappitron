// Platform photo encoder: Canvas/createImageBitmap on web, native ImageIO/ImageDecoder on iOS &
// Android (`photo_encoder_io.dart`), and none on unsupported/desktop platforms.

export 'photo_encoder_stub.dart'
    if (dart.library.js_interop) 'photo_encoder_web.dart'
    if (dart.library.io) 'photo_encoder_io.dart';
