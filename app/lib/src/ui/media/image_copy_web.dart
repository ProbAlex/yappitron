// Web: the picture is drawn on a canvas, exported as PNG and written with the async clipboard API.
// Browsers take PNG for images, so a JPEG or WebP is converted first. Every step may fail (no
// permission, an old browser, a format the browser cannot decode); the result says which.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// True when the browser has both the async clipboard and ClipboardItem.
bool get imageCopySupported {
  final nav = web.window.navigator as JSObject;
  return nav.hasProperty('clipboard'.toJS).toDart && globalContext.hasProperty('ClipboardItem'.toJS).toDart;
}

Future<web.Blob> _toPngBlob(Uint8List bytes, String mime) async {
  if (mime.toLowerCase() == 'image/png') {
    return web.Blob(
      <JSAny>[bytes.toJS].toJS,
      web.BlobPropertyBag(type: 'image/png'),
    );
  }
  final url = web.URL.createObjectURL(
    web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: mime)),
  );
  try {
    final img = web.document.createElement('img') as web.HTMLImageElement;
    final loaded = Completer<bool>();
    img.onload = ((web.Event _) {
      if (!loaded.isCompleted) loaded.complete(true);
    }).toJS;
    img.onerror = ((web.Event _) {
      if (!loaded.isCompleted) loaded.complete(false);
    }).toJS;
    img.src = url;
    if (!await loaded.future) throw StateError('image decode failed');

    final canvas =
        web.document.createElement('canvas') as web.HTMLCanvasElement;
    canvas.width = img.naturalWidth;
    canvas.height = img.naturalHeight;
    final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D?;
    if (ctx == null) throw StateError('2d context unavailable');
    ctx.drawImage(img, 0, 0);

    final png = Completer<web.Blob?>();
    canvas.toBlob(((web.Blob? b) {
      if (!png.isCompleted) png.complete(b);
    }).toJS, 'image/png');
    final blob = await png.future;
    if (blob == null) throw StateError('png export failed');
    return blob;
  } finally {
    web.URL.revokeObjectURL(url);
  }
}

Future<bool> copyImage(Uint8List bytes, String mime) async {
  try {
    // Invoke navigator.clipboard.write synchronously within the tap gesture, passing a Promise
    // that resolves to the PNG Blob, so Safari preserves transient user activation.
    final blobPromise = _toPngBlob(bytes, mime).toJS;
    final items = JSObject()..setProperty('image/png'.toJS, blobPromise);
    await web.window.navigator.clipboard
        .write([web.ClipboardItem(items)].toJS)
        .toDart;
    return true;
  } catch (_) {
    return false;
  }
}
