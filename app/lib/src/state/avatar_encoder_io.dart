// Native IO avatar encoder: uses NativeMedia.encodePhoto (ImageIO on iOS, ImageDecoder on Android)
// for square-cropped metadata-stripped JPEG encoding, and falls back to dart:ui on desktop / VM tests.

import 'dart:io';
import 'dart:typed_data';

import '../platform/native_media.dart';
import 'avatar_encoder_stub.dart' as ui_encoder;

Future<Uint8List?> encodeAvatarPlatform(
  Uint8List rawBytes, {
  required int maxEdge,
  required int maxPlainBytes,
}) async {
  if (Platform.isAndroid || Platform.isIOS) {
    final res = await NativeMedia.encodePhoto(
      bytes: rawBytes,
      maxEdge: maxEdge,
      quality: 85,
      stripMetadata: true,
      squareCrop: true,
      forceJpeg: true,
    );
    if (res != null && res.bytes.isNotEmpty) {
      return res.bytes;
    }
  }
  return ui_encoder.encodeAvatarPlatform(
    rawBytes,
    maxEdge: maxEdge,
    maxPlainBytes: maxPlainBytes,
  );
}
