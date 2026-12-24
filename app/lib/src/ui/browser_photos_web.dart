// Web: a file input that accepts the photo types, so iPhone Safari offers the photo library
// (HEIC included). It is opened from a tap on the attach menu, so the browser allows it.

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

class BrowserPick {
  const BrowserPick(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

bool get browserPickSupported => true;

/// Opens the browser's file dialog for [accept] (for example "image/*,image/heic"). Returns what
/// was chosen, or nothing if the person cancels.
Future<List<BrowserPick>> pickPhotosInBrowser({required String accept, bool camera = false}) async {
  final input = web.document.createElement('input') as web.HTMLInputElement;
  input
    ..type = 'file'
    ..multiple = !camera
    ..accept = accept;
  if (camera) input.setAttribute('capture', 'environment');
  input.style.display = 'none';
  web.document.body?.appendChild(input);
  final chosen = Completer<List<web.File>>();
  input.addEventListener(
    'change',
    ((web.Event _) {
      final list = input.files;
      final files = <web.File>[];
      for (var i = 0; list != null && i < list.length; i++) {
        final f = list.item(i);
        if (f != null) files.add(f);
      }
      if (!chosen.isCompleted) chosen.complete(files);
    }).toJS,
  );
  input.addEventListener(
    'cancel',
    ((web.Event _) {
      if (!chosen.isCompleted) chosen.complete(const []);
    }).toJS,
  );
  input.click();
  final files = await chosen.future;
  input.remove();
  final out = <BrowserPick>[];
  for (final f in files) {
    final buffer = await f.arrayBuffer().toDart;
    out.add(BrowserPick(f.name, buffer.toDart.asUint8List()));
  }
  return out;
}
