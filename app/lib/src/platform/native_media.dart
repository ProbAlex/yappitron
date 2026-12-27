// Dart bridge for `tech.leafyserver.yappitron/media` (implemented in Swift `YapPhotoEncoder`
// on iOS and Kotlin `YapMediaHandler` on Android):
// - `encodePhoto`: decodes HEIC/HEIF/AVIF/TIFF/JPEG/PNG/WebP, applies EXIF orientation, strips
//   all EXIF/GPS/XMP metadata, optionally scales down the long edge, and encodes JPEG or PNG.
// - `saveToGallery`: saves images/videos to Photos (iOS) or MediaStore (Android).
// - `openAppSettings`: opens OS settings for Yappitron.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class NativeEncodedPhoto {
  const NativeEncodedPhoto({
    required this.bytes,
    required this.mime,
    required this.width,
    required this.height,
  });

  final Uint8List bytes;
  final String mime;
  final int width;
  final int height;
}

abstract final class NativeMedia {
  static const _channel = MethodChannel('tech.leafyserver.yappitron/media');

  /// True on iOS and Android where the native handler is registered.
  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// Encodes a photo natively. Returns null on unsupported platforms or decode/encode failure.
  static Future<NativeEncodedPhoto?> encodePhoto({
    required Uint8List bytes,
    int? maxEdge,
    int quality = 85,
    bool stripMetadata = true,
    bool squareCrop = false,
    bool forceJpeg = false,
  }) async {
    if (!isSupported || bytes.isEmpty) return null;
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('encodePhoto', {
        'bytes': bytes,
        if (maxEdge != null && maxEdge > 0) 'maxEdge': maxEdge,
        'quality': quality.clamp(1, 100),
        'stripMetadata': stripMetadata,
        if (squareCrop) 'squareCrop': true,
        if (forceJpeg) 'forceJpeg': true,
      });
      if (raw == null) return null;
      final outBytes = raw['bytes'];
      final mime = raw['mime'];
      final width = raw['width'];
      final height = raw['height'];
      if (outBytes is! Uint8List || mime is! String || width is! int || height is! int) {
        return null;
      }
      if (outBytes.isEmpty || width < 1 || height < 1) return null;
      return NativeEncodedPhoto(bytes: outBytes, mime: mime, width: width, height: height);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Saves an image or video into the device's gallery / Photos library.
  static Future<bool> saveToGallery({
    required Uint8List bytes,
    required String name,
    required String mime,
  }) async {
    if (!isSupported || bytes.isEmpty) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('saveToGallery', {
        'bytes': bytes,
        'name': name,
        'mime': mime,
      });
      return ok == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Opens the operating system's settings page for Yappitron.
  static Future<bool> openAppSettings() async {
    if (!isSupported) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('openAppSettings');
      return ok == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
