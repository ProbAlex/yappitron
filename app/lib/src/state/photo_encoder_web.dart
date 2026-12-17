// Web: the browser decodes the photo (createImageBitmap, or an img element when that fails), draws
// it on a canvas and encodes it again. Re-encoding drops every metadata block (location, camera,
// comments) and applies the orientation, because the pixels are drawn the right way up.

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'photo_plan.dart';

/// The browser encoder, on the web.
PhotoEncoder? get platformPhotoEncoder => const BrowserPhotoEncoder();

const _jpegQuality = 0.85;

class BrowserPhotoEncoder implements PhotoEncoder {
  const BrowserPhotoEncoder();

  @override
  Future<EncodedPhoto?> encode(Uint8List bytes, {required bool png, int? maxEdge, int? maxArea}) async {
    final source = await _decode(bytes);
    if (source == null) return null;
    try {
      final (w0, h0) = source.size;
      if (w0 < 1 || h0 < 1) return null;
      final (w, h) = fitSize(w0, h0, maxEdge: maxEdge, maxArea: maxArea);
      final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement;
      canvas.width = w;
      canvas.height = h;
      final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D;
      if (!png) {
        // JPEG has no transparency: a transparent area would come out black.
        ctx.fillStyle = '#ffffff'.toJS;
        ctx.fillRect(0, 0, w.toDouble(), h.toDouble());
      }
      ctx.drawImage(source.image, 0, 0, w.toDouble(), h.toDouble());
      final blob = await _toBlob(canvas, png ? 'image/png' : 'image/jpeg');
      if (blob == null) return null;
      final buffer = await blob.arrayBuffer().toDart;
      return EncodedPhoto(bytes: buffer.toDart.asUint8List(), width: w, height: h);
    } finally {
      source.close();
    }
  }
}

class _Source {
  _Source(this.image, this.size, this._close);
  final JSObject image;
  final (int, int) size;
  final void Function() _close;
  void close() => _close();
}

/// Decodes with createImageBitmap, applying the EXIF orientation, or with an img element.
Future<_Source?> _decode(Uint8List bytes) async {
  final blob = web.Blob([bytes.toJS].toJS);
  try {
    final bitmap = await web.window
        .createImageBitmap(blob, web.ImageBitmapOptions(imageOrientation: 'from-image'))
        .toDart;
    return _Source(bitmap, (bitmap.width, bitmap.height), () => bitmap.close());
  } catch (_) {
    // Not every browser decodes every format here. The img element is the second chance.
  }
  final url = web.URL.createObjectURL(blob);
  final img = web.HTMLImageElement()..src = url;
  final loaded = Completer<bool>();
  img.onload = ((web.Event _) => loaded.complete(true)).toJS;
  img.onerror = ((web.Event _) => loaded.complete(false)).toJS;
  final ok = await loaded.future;
  if (!ok || img.naturalWidth == 0) {
    web.URL.revokeObjectURL(url);
    return null;
  }
  return _Source(img, (img.naturalWidth, img.naturalHeight), () => web.URL.revokeObjectURL(url));
}

Future<web.Blob?> _toBlob(web.HTMLCanvasElement canvas, String type) {
  final done = Completer<web.Blob?>();
  canvas.toBlob(((web.Blob? b) => done.complete(b)).toJS, type, (type == 'image/jpeg' ? _jpegQuality : 1.0).toJS);
  return done.future;
}
