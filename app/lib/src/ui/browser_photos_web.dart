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
  Timer? focusTimer;

  List<web.File> readFiles() {
    final list = input.files;
    final files = <web.File>[];
    for (var i = 0; list != null && i < list.length; i++) {
      final f = list.item(i);
      if (f != null) files.add(f);
    }
    return files;
  }

  void complete(List<web.File> files) {
    focusTimer?.cancel();
    focusTimer = null;
    if (!chosen.isCompleted) chosen.complete(files);
  }

  final onChange = ((web.Event _) => complete(readFiles())).toJS;
  final onCancel = ((web.Event _) => complete(const [])).toJS;
  // Safari and some OS file pickers do not reliably dispatch `cancel` on <input type="file">.
  // When the window regains focus after dismissal, wait briefly for a trailing `change` event;
  // if none arrives and no files were picked, resolve empty so callers never lock up.
  final onFocus = ((web.Event _) {
    focusTimer?.cancel();
    focusTimer = Timer(const Duration(milliseconds: 400), () {
      if (chosen.isCompleted) return;
      complete(readFiles());
    });
  }).toJS;

  input.addEventListener('change', onChange);
  input.addEventListener('cancel', onCancel);
  web.window.addEventListener('focus', onFocus);

  final List<web.File> files;
  try {
    input.click();
    files = await chosen.future;
  } finally {
    focusTimer?.cancel();
    web.window.removeEventListener('focus', onFocus);
    input.remove();
  }

  final out = <BrowserPick>[];
  for (final f in files) {
    final buffer = await f.arrayBuffer().toDart;
    out.add(BrowserPick(f.name, buffer.toDart.asUint8List()));
  }
  return out;
}
