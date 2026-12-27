// Web avatar encoder: decodes via createImageBitmap(imageOrientation: 'from-image') with an
// <img> fallback, center-crops to a square (<= 320px), composites over opaque white, and
// encodes JPEG along the quality ladder [0.85, 0.72, 0.55] until <= maxPlainBytes.

import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

const _qualityLadder = [0.85, 0.72, 0.55];

Future<Uint8List?> encodeAvatarPlatform(
  Uint8List rawBytes, {
  required int maxEdge,
  required int maxPlainBytes,
}) async {
  final source = await _decode(rawBytes);
  if (source == null) return null;
  try {
    final (w0, h0) = source.size;
    if (w0 < 1 || h0 < 1) return null;

    final sSide = math.min(w0, h0);
    final sx = ((w0 - sSide) / 2).floorToDouble();
    final sy = ((h0 - sSide) / 2).floorToDouble();
    final dst = math.min(maxEdge, sSide);

    final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement;
    canvas.width = dst;
    canvas.height = dst;
    final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    ctx.fillStyle = '#ffffff'.toJS;
    ctx.fillRect(0, 0, dst.toDouble(), dst.toDouble());
    ctx.drawImage(
      source.image,
      sx,
      sy,
      sSide.toDouble(),
      sSide.toDouble(),
      0,
      0,
      dst.toDouble(),
      dst.toDouble(),
    );

    Uint8List? lastBytes;
    for (final q in _qualityLadder) {
      final blob = await _toJpegBlob(canvas, q);
      if (blob == null) continue;
      final buffer = await blob.arrayBuffer().toDart;
      final bytes = buffer.toDart.asUint8List();
      lastBytes = bytes;
      if (bytes.length <= maxPlainBytes) {
        return bytes;
      }
    }
    return lastBytes;
  } finally {
    source.close();
  }
}

class _AvatarSource {
  _AvatarSource(this.image, this.size, this._close);
  final web.CanvasImageSource image;
  final (int, int) size;
  final void Function() _close;
  void close() => _close();
}

Future<_AvatarSource?> _decode(Uint8List bytes) async {
  final blob = web.Blob([bytes.toJS].toJS);
  try {
    final bitmap = await web.window
        .createImageBitmap(blob, web.ImageBitmapOptions(imageOrientation: 'from-image'))
        .toDart;
    return _AvatarSource(bitmap, (bitmap.width, bitmap.height), () => bitmap.close());
  } catch (_) {
    // Fallback to HTMLImageElement for formats/browsers where createImageBitmap fails.
  }
  final url = web.URL.createObjectURL(blob);
  final img = web.HTMLImageElement()..src = url;
  final loaded = Completer<bool>();
  img.onload = ((web.Event _) {
    if (!loaded.isCompleted) loaded.complete(true);
  }).toJS;
  img.onerror = ((web.Event _) {
    if (!loaded.isCompleted) loaded.complete(false);
  }).toJS;
  final ok = await loaded.future;
  if (!ok || img.naturalWidth == 0 || img.naturalHeight == 0) {
    web.URL.revokeObjectURL(url);
    return null;
  }
  return _AvatarSource(img, (img.naturalWidth, img.naturalHeight), () => web.URL.revokeObjectURL(url));
}

Future<web.Blob?> _toJpegBlob(web.HTMLCanvasElement canvas, double quality) {
  final done = Completer<web.Blob?>();
  canvas.toBlob(((web.Blob? b) => done.complete(b)).toJS, 'image/jpeg', quality.toJS);
  return done.future;
}
