// What happens to a photo before it is sent. This file is pure: it reads the first bytes of a file
// and decides, and never decodes or encodes anything. The browser work is in photo_encoder.dart
// (see photo_prepare.dart for how the two meet).
//
// The decision is made from the bytes. The file name and the sender's type say only what the file
// claims to be, and are used just for files whose bytes match nothing we know.

import 'dart:math' as math;
import 'dart:typed_data';

import 'settings.dart' show PhotoQuality;

/// The longest edge of a photo under the standard setting.
const standardMaxEdge = 2560;

/// The most pixels a photo keeps under the original setting. Safari cannot draw a canvas bigger
/// than this, so a bigger photo is scaled down to fit it (the largest iPhone photos are about 12
/// million pixels, so this rarely applies).
const originalMaxArea = 16000000;

enum PhotoFormat { jpeg, png, webp, gif, heif, avif, tiff, bmp, svg, other }

/// Decides what is done to a photo.
sealed class PhotoPlan {
  const PhotoPlan();
}

/// Leave the pixels alone. The metadata stripper still runs when the setting is on.
final class PassPhoto extends PhotoPlan {
  const PassPhoto();
}

/// Decode the photo and encode it again (this removes all metadata and applies the orientation).
final class ReencodePhoto extends PhotoPlan {
  const ReencodePhoto({required this.png, this.maxEdge, this.maxArea});

  /// PNG (the photo has transparency), otherwise JPEG at quality 0.85.
  final bool png;
  final int? maxEdge;
  final int? maxArea;
}

/// Do not send it.
final class RefusePhoto extends PhotoPlan {
  const RefusePhoto(this.reason);
  final PhotoRefuseReason reason;
}

enum PhotoRefuseReason {
  /// A format this device cannot convert, so it cannot be stripped of its location data.
  unsupportedFormat,

  /// The bytes look like a photo but the browser cannot read them.
  damaged,
}

/// The first bytes of [b] decide the format. Unknown bytes are [PhotoFormat.other].
PhotoFormat sniffPhotoFormat(Uint8List b) {
  bool at(int i, String s) {
    if (i + s.length > b.length) return false;
    for (var k = 0; k < s.length; k++) {
      if (b[i + k] != s.codeUnitAt(k)) return false;
    }
    return true;
  }

  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return PhotoFormat.jpeg;
  if (b.length >= 8 && b[0] == 0x89 && at(1, 'PNG\r\n\x1a\n')) return PhotoFormat.png;
  if (at(0, 'RIFF') && at(8, 'WEBP')) return PhotoFormat.webp;
  if (at(0, 'GIF8')) return PhotoFormat.gif;
  if (at(4, 'ftyp')) {
    if (at(8, 'avif') || at(8, 'avis')) return PhotoFormat.avif;
    for (final brand in const ['heic', 'heix', 'hevc', 'hevx', 'heim', 'heis', 'heif', 'mif1', 'msf1']) {
      if (at(8, brand)) return PhotoFormat.heif;
    }
    // Other brands are video or audio containers (mp4, mov, m4a): not photos.
    return PhotoFormat.other;
  }
  if (at(0, 'II*\x00') || at(0, 'MM\x00*')) return PhotoFormat.tiff;
  if (at(0, 'BM') && b.length > 14) return PhotoFormat.bmp;
  if (_looksLikeSvg(b)) return PhotoFormat.svg;
  return PhotoFormat.other;
}

bool _looksLikeSvg(Uint8List b) {
  final head = String.fromCharCodes(b.sublist(0, b.length < 1024 ? b.length : 1024)).toLowerCase();
  return head.contains('<svg');
}

/// Whether a file that the bytes do not identify still says it is a picture. Such a file is tried
/// as a photo, so a HEIC with damaged bytes is refused rather than sent.
bool claimsToBeImage(String name, String mime) {
  if (mime.startsWith('image/')) return mime != 'image/svg+xml';
  final dot = name.lastIndexOf('.');
  if (dot < 0) return false;
  const exts = {'jpg', 'jpeg', 'jfif', 'png', 'webp', 'gif', 'heic', 'heif', 'avif', 'tif', 'tiff', 'bmp'};
  return exts.contains(name.substring(dot + 1).toLowerCase());
}

/// Whether a file named like this is HEIC, HEIF, AVIF or TIFF (formats this device cannot strip).
bool isUnstrippableName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return false;
  const exts = {'heic', 'heif', 'avif', 'tif', 'tiff'};
  return exts.contains(name.substring(dot + 1).toLowerCase());
}

/// Decides the plan for one file.
///
/// [canConvert] is true where the browser can decode and encode photos (the web app). Without it
/// (the native apps) photos keep today's path, and only formats the metadata stripper cannot
/// read are refused.
PhotoPlan planPhoto({
  required PhotoFormat format,
  required String name,
  required String mime,
  required bool canConvert,
  required bool strip,
  required PhotoQuality quality,
  bool hasAlpha = false,
  bool animated = false,
}) {
  final scaleEdge = quality == PhotoQuality.standard ? standardMaxEdge : null;
  final scaleArea = quality == PhotoQuality.original ? originalMaxArea : null;
  ReencodePhoto jpeg() => ReencodePhoto(png: false, maxEdge: scaleEdge, maxArea: scaleArea);

  if (format == PhotoFormat.svg) return const PassPhoto();
  if (format == PhotoFormat.other) {
    // Not identified: a file that claims to be a picture is tried as one, a document or video is not.
    if (!claimsToBeImage(name, mime)) return const PassPhoto();
    if (canConvert) return jpeg();
    return isUnstrippableName(name) ? const RefusePhoto(PhotoRefuseReason.unsupportedFormat) : const PassPhoto();
  }
  if (format == PhotoFormat.gif) return const PassPhoto();
  if (animated) return const PassPhoto(); // animated WebP and APNG: frames stay as they are
  switch (format) {
    case PhotoFormat.heif:
    case PhotoFormat.avif:
    case PhotoFormat.tiff:
      if (!canConvert) return const RefusePhoto(PhotoRefuseReason.unsupportedFormat);
      return jpeg();
    case PhotoFormat.bmp:
      // BMP holds no metadata, but the browser draws it all the same. Convert only where we can.
      return canConvert ? jpeg() : const PassPhoto();
    case PhotoFormat.jpeg:
    case PhotoFormat.png:
    case PhotoFormat.webp:
      if (!canConvert) return const PassPhoto();
      // Original quality and the setting to keep metadata: send the file exactly as it is.
      if (!strip && quality == PhotoQuality.original) return const PassPhoto();
      return format == PhotoFormat.jpeg || !hasAlpha
          ? jpeg()
          : ReencodePhoto(png: true, maxEdge: scaleEdge, maxArea: scaleArea);
    case PhotoFormat.gif:
    case PhotoFormat.svg:
    case PhotoFormat.other:
      return const PassPhoto();
  }
}

/// The size a photo is drawn at: scaled down (never up) so the long edge is at most [maxEdge] and
/// the area is at most [maxArea]. Returns (width, height), at least 1 pixel each.
(int, int) fitSize(int w, int h, {int? maxEdge, int? maxArea}) {
  if (w < 1 || h < 1) return (1, 1);
  var scale = 1.0;
  if (maxEdge != null && (w > maxEdge || h > maxEdge)) {
    scale = math.min(scale, maxEdge / math.max(w, h));
  }
  if (maxArea != null && w * h > maxArea) {
    scale = math.min(scale, math.sqrt(maxArea / (w * h)));
  }
  final tw = (w * scale).floor();
  final th = (h * scale).floor();
  return (tw < 1 ? 1 : tw, th < 1 ? 1 : th);
}

/// The file name after conversion: the same name with the new extension.
String convertedName(String name, {required bool png}) {
  final dot = name.lastIndexOf('.');
  final base = dot > 0 ? name.substring(0, dot) : name;
  return '$base.${png ? 'png' : 'jpg'}';
}

/// Whether a PNG or WebP has transparency (so converting it to JPEG would lose it).
bool photoHasAlpha(Uint8List b, PhotoFormat format) {
  if (format == PhotoFormat.png) {
    // IHDR is always first: colour type at byte 25 (4 = grey with alpha, 6 = RGBA), or a tRNS chunk.
    if (b.length > 25 && (b[25] == 4 || b[25] == 6)) return true;
    return _pngHasChunk(b, 'tRNS');
  }
  if (format == PhotoFormat.webp) {
    if (b.length < 21) return false;
    final tag = String.fromCharCodes(b.sublist(12, 16));
    if (tag == 'VP8X') return (b[20] & 0x10) != 0;
    if (tag == 'VP8L' && b.length > 24) return ((b[24] >> 4) & 1) == 1;
  }
  return false;
}

/// Whether an animated WebP (VP8X animation flag) or an APNG (an acTL chunk before the image data).
bool photoIsAnimated(Uint8List b, PhotoFormat format) {
  if (format == PhotoFormat.webp) {
    return b.length > 20 && String.fromCharCodes(b.sublist(12, 16)) == 'VP8X' && (b[20] & 0x02) != 0;
  }
  if (format == PhotoFormat.png) return _pngHasChunk(b, 'acTL', stopAt: 'IDAT');
  return false;
}

bool _pngHasChunk(Uint8List b, String type, {String stopAt = 'IEND'}) {
  var pos = 8;
  while (pos + 8 <= b.length) {
    final length = (b[pos] << 24) | (b[pos + 1] << 16) | (b[pos + 2] << 8) | b[pos + 3];
    final name = String.fromCharCodes(b.sublist(pos + 4, pos + 8));
    if (name == type) return true;
    if (name == stopAt || name == 'IEND') return false;
    if (length < 0) return false;
    pos += 12 + length;
  }
  return false;
}

/// Turns the bytes of a photo into a photo the browser can draw and encode again. Null means the
/// browser cannot read the bytes.
abstract interface class PhotoEncoder {
  Future<EncodedPhoto?> encode(Uint8List bytes, {required bool png, int? maxEdge, int? maxArea});
}

class EncodedPhoto {
  const EncodedPhoto({required this.bytes, required this.width, required this.height, this.mime});
  final Uint8List bytes;
  final int width;
  final int height;

  /// Actual output MIME type when decided by the encoder (e.g. native alpha detection).
  final String? mime;
}
