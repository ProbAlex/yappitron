// Square, metadata-stripped profile photo encoder (320x320 max, <= 200 KiB).
// Dispatches to Canvas/createImageBitmap on Web, native ImageIO/ImageDecoder on iOS/Android,
// and dart:ui PictureRecorder on desktop/VM tests.

import 'dart:typed_data';

import '../api/api_client.dart';
import 'avatar_encoder_stub.dart'
    if (dart.library.js_interop) 'avatar_encoder_web.dart'
    if (dart.library.io) 'avatar_encoder_io.dart' as platform;
import 'photo_plan.dart';

/// Maximum raw input image size accepted from the user's file picker (25 MiB).
const int maxAvatarInputBytes = 25 * 1024 * 1024;

/// Maximum encoded plaintext avatar size before E2EE sealing (200 KiB).
const int maxAvatarPlainBytes = 200 * 1024;

/// Target square edge in pixels (never upscaled past the source's short edge).
const int avatarEdgePx = 320;

/// Returns true iff [bytes] start with valid JPEG (`FF D8 FF`) or PNG (`89 50 4E 47 0D 0A 1A 0A`)
/// magic bytes.
bool isValidAvatarMagic(Uint8List bytes) {
  if (bytes.length >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
    return true;
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return true;
  }
  return false;
}

bool _isSvgOrXml(Uint8List bytes) {
  if (sniffPhotoFormat(bytes) == PhotoFormat.svg) return true;
  final prefixLen = bytes.length < 1024 ? bytes.length : 1024;
  final head = String.fromCharCodes(bytes.sublist(0, prefixLen)).trimLeft().toLowerCase();
  return head.startsWith('<svg') || head.startsWith('<?xml') || head.contains('<svg');
}

/// Decodes [rawBytes], center-crops to a square (at most [avatarEdgePx]x[avatarEdgePx]),
/// composites transparency over opaque white, strips all EXIF/GPS/XMP metadata, and compresses
/// to <= [maxAvatarPlainBytes]. Throws [ApiException] with a user-facing message on rejection.
Future<Uint8List> encodeAvatarImage(Uint8List rawBytes) async {
  if (rawBytes.isEmpty) {
    throw ApiException(0, 'Please choose a valid image.');
  }
  if (rawBytes.length > maxAvatarInputBytes) {
    throw ApiException(0, 'This image is too large (the limit is 25 MB).');
  }
  if (_isSvgOrXml(rawBytes)) {
    throw ApiException(0, 'SVG images cannot be used as a profile photo.');
  }

  final encoded = await platform.encodeAvatarPlatform(
    rawBytes,
    maxEdge: avatarEdgePx,
    maxPlainBytes: maxAvatarPlainBytes,
  );
  if (encoded == null || encoded.isEmpty) {
    throw ApiException(0, 'Could not read this image. Please try a JPEG or PNG photo.');
  }
  if (encoded.length > maxAvatarPlainBytes) {
    throw ApiException(0, 'This image is too large even after resizing. Please try another photo.');
  }
  if (!isValidAvatarMagic(encoded)) {
    throw ApiException(0, 'Could not encode this image into a valid profile photo.');
  }
  return encoded;
}
