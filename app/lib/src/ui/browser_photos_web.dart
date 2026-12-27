// Web: a file input that accepts the photo types, so iPhone Safari offers the photo library
// (HEIC included). It is opened from a tap on the attach menu, so the browser allows it.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../api/api_client.dart';
import '../state/app_state.dart';
import 'strings/chat.dart';

class BrowserPick {
  const BrowserPick(this.name, this.bytes, {this.mime = ''});
  final String name;
  final Uint8List bytes;
  final String mime;
}

bool get browserPickSupported => true;

/// Opens the browser's file dialog for [accept] (for example "image/*,image/heic"). Returns what
/// was chosen, or nothing if the person cancels.
Future<List<BrowserPick>> pickPhotosInBrowser({
  required String accept,
  bool capture = false,
  bool multiple = true,
}) async {
  final input = web.document.createElement('input') as web.HTMLInputElement;
  input
    ..type = 'file'
    ..multiple = multiple && !capture
    ..accept = accept;
  if (capture) input.setAttribute('capture', 'environment');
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
  final supportsCancelEvent = input.hasProperty('oncancel'.toJS).toDart;
  // Older browsers and WebViews that lack native <input type="file"> `cancel` events rely on
  // window `focus` after dismissal. Wait 1500ms before treating an empty selection as cancel so
  // slow iOS Safari / iCloud video and HEIC transcodes are never truncated.
  final onFocus = supportsCancelEvent
      ? null
      : ((web.Event _) {
          focusTimer?.cancel();
          focusTimer = Timer(const Duration(milliseconds: 1500), () {
            if (chosen.isCompleted) return;
            complete(readFiles());
          });
        }).toJS;

  input.addEventListener('change', onChange);
  input.addEventListener('cancel', onCancel);
  if (onFocus != null) {
    web.window.addEventListener('focus', onFocus);
  }

  final List<web.File> files;
  try {
    input.click();
    files = await chosen.future;
  } finally {
    focusTimer?.cancel();
    if (onFocus != null) {
      web.window.removeEventListener('focus', onFocus);
    }
    input.remove();
  }

  for (final f in files) {
    if (f.size > maxAttachmentBytes) {
      throw ApiException(0, ChatStrings.fileTooLarge);
    }
  }

  final out = <BrowserPick>[];
  for (final f in files) {
    final buffer = await f.arrayBuffer().toDart;
    out.add(BrowserPick(f.name, buffer.toDart.asUint8List(), mime: f.type));
  }
  return out;
}
