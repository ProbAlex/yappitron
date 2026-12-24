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

Future<bool> copyImage(Uint8List bytes, String mime) async {
  final url = web.URL.createObjectURL(web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: mime)));
  try {
    final img = web.document.createElement('img') as web.HTMLImageElement;
    final loaded = Completer<bool>();
    img.onload = ((web.Event _) => loaded.complete(true)).toJS;
    img.onerror = ((web.Event _) => loaded.complete(false)).toJS;
    img.src = url;
    if (!await loaded.future) return false;

    final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement;
    canvas.width = img.naturalWidth;
    canvas.height = img.naturalHeight;
    final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D?;
    if (ctx == null) return false;
    ctx.drawImage(img, 0, 0);

    final png = Completer<web.Blob?>();
    canvas.toBlob(((web.Blob? b) => png.complete(b)).toJS, 'image/png');
    final blob = await png.future;
    if (blob == null) return false;

    final items = JSObject()..setProperty('image/png'.toJS, blob);
    await web.window.navigator.clipboard.write([web.ClipboardItem(items)].toJS).toDart;
    return true;
  } catch (_) {
    return false;
  } finally {
    web.URL.revokeObjectURL(url);
  }
}
