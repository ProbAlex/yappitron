// Native IO photo encoder: on iOS & Android delegates to `tech.leafyserver.yappitron/media`
// (ImageIO on iOS, ImageDecoder/BitmapFactory on Android) so HEIC/HEIF/AVIF/TIFF photos decode
// cleanly, apply EXIF orientation, strip all metadata, and scale to Standard 2560px.
// Desktop (Linux/macOS/Windows) keeps `null`, falling back to the lossless metadata stripper.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../platform/native_media.dart';
import 'photo_plan.dart';

PhotoEncoder? get platformPhotoEncoder =>
    (Platform.isIOS || Platform.isAndroid) ? const NativePhotoEncoder() : null;

class NativePhotoEncoder implements PhotoEncoder {
  const NativePhotoEncoder();

  @override
  Future<EncodedPhoto?> encode(Uint8List bytes, {required bool png, int? maxEdge, int? maxArea}) async {
    var effectiveMaxEdge = maxEdge;
    if (effectiveMaxEdge == null && maxArea != null && maxArea > 0) {
      // Conservative edge cap when only maxArea is requested (e.g. Original quality).
      effectiveMaxEdge = math.sqrt(maxArea).floor();
    }
    final res = await NativeMedia.encodePhoto(
      bytes: bytes,
      maxEdge: effectiveMaxEdge,
      quality: 85,
      stripMetadata: true,
    );
    if (res == null) return null;
    return EncodedPhoto(
      bytes: res.bytes,
      width: res.width,
      height: res.height,
      mime: res.mime,
    );
  }
}
