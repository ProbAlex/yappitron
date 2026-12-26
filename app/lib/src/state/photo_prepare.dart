// Prepares the photos of a message before they are encrypted and sent: converts or re-encodes
// them where the plan says so (photo_plan.dart), strips metadata from the rest, or refuses.

import 'dart:typed_data';

import 'app_state.dart' show OutgoingFile;
import 'image_size.dart';
import 'photo_plan.dart';
import 'settings.dart' show PhotoQuality;
import 'strip_metadata.dart';

/// A photo that cannot be sent. [reason] says why; [encoderMissing] is true on the native apps.
class PhotoRefused implements Exception {
  PhotoRefused(this.reason, {required this.encoderMissing});
  final PhotoRefuseReason reason;
  final bool encoderMissing;
}

/// The file as it will be sent. Returns [f] itself when nothing changes.
Future<OutgoingFile> preparePhoto(
  OutgoingFile f, {
  required bool strip,
  required PhotoQuality quality,
  required PhotoEncoder? encoder,
}) async {
  final format = sniffPhotoFormat(f.bytes);
  final plan = planPhoto(
    format: format,
    name: f.name,
    mime: f.mime,
    canConvert: encoder != null,
    strip: strip,
    quality: quality,
    hasAlpha: photoHasAlpha(f.bytes, format),
    animated: photoIsAnimated(f.bytes, format),
  );
  switch (plan) {
    case PassPhoto():
      return _strippedOrSame(f, strip: strip);
    case RefusePhoto(:final reason):
      throw PhotoRefused(reason, encoderMissing: encoder == null);
    case ReencodePhoto():
      final out = await encoder!.encode(f.bytes, png: plan.png, maxEdge: plan.maxEdge, maxArea: plan.maxArea);
      if (out == null) {
        // Not decodable here. A JPEG or PNG that the browser cannot read is damaged; anything else is a
        // format this browser cannot show.
        final damaged = format == PhotoFormat.jpeg || format == PhotoFormat.png || format == PhotoFormat.webp;
        throw PhotoRefused(
          damaged ? PhotoRefuseReason.damaged : PhotoRefuseReason.unsupportedFormat,
          encoderMissing: false,
        );
      }
      final outMime = out.mime ?? (plan.png ? 'image/png' : 'image/jpeg');
      final outPng = outMime == 'image/png';
      return OutgoingFile(
        name: convertedName(f.name, png: outPng),
        mime: outMime,
        bytes: out.bytes,
        width: out.width,
        height: out.height,
      );
  }
}

Future<OutgoingFile> _strippedOrSame(OutgoingFile f, {required bool strip}) async {
  if (!strip) return f;
  final clean = stripImageMetadata(f.bytes);
  if (identical(clean, f.bytes)) return f;
  return _measured(f, clean);
}

/// The same file with other bytes, measured again so its width and height stay right.
Future<OutgoingFile> _measured(OutgoingFile f, Uint8List bytes) async {
  final size = await imageSize(bytes);
  return OutgoingFile(
    name: f.name,
    mime: f.mime,
    bytes: bytes,
    width: size?.$1 ?? f.width,
    height: size?.$2 ?? f.height,
  );
}
