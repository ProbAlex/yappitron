// Desktop / Flutter VM / fallback avatar encoder using dart:ui.
// Decodes via instantiateImageCodec, center-crops to a square on an opaque white canvas,
// and exports PNG, stepping the edge down (320 -> 256 -> 192 -> 128) if needed to stay
// within maxPlainBytes.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

Future<Uint8List?> encodeAvatarPlatform(
  Uint8List rawBytes, {
  required int maxEdge,
  required int maxPlainBytes,
}) async {
  ui.Codec? codec;
  ui.Image? srcImage;
  try {
    codec = await ui.instantiateImageCodec(rawBytes);
    final frame = await codec.getNextFrame();
    srcImage = frame.image;
    final w = srcImage.width;
    final h = srcImage.height;
    if (w < 1 || h < 1) return null;

    final sSide = math.min(w, h);
    final sx = (w - sSide) / 2.0;
    final sy = (h - sSide) / 2.0;
    final srcRect = ui.Rect.fromLTWH(sx, sy, sSide.toDouble(), sSide.toDouble());

    final initialDst = math.min(maxEdge, sSide);
    final edges = <int>[
      initialDst,
      for (final step in const [256, 192, 128])
        if (step < initialDst) step,
    ];

    Uint8List? lastBytes;
    for (final dst in edges) {
      final recorder = ui.PictureRecorder();
      final bounds = ui.Rect.fromLTWH(0, 0, dst.toDouble(), dst.toDouble());
      final canvas = ui.Canvas(recorder, bounds);
      canvas.drawRect(bounds, ui.Paint()..color = const ui.Color(0xFFFFFFFF));
      canvas.drawImageRect(
        srcImage,
        srcRect,
        bounds,
        ui.Paint()..filterQuality = ui.FilterQuality.high,
      );
      final picture = recorder.endRecording();
      ui.Image? outImage;
      try {
        outImage = await picture.toImage(dst, dst);
        final byteData = await outImage.toByteData(format: ui.ImageByteFormat.png);
        if (byteData == null) continue;
        final encoded = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
        lastBytes = encoded;
        if (encoded.length <= maxPlainBytes) {
          return encoded;
        }
      } finally {
        outImage?.dispose();
        picture.dispose();
      }
    }
    return lastBytes;
  } catch (_) {
    return null;
  } finally {
    srcImage?.dispose();
    codec?.dispose();
  }
}
