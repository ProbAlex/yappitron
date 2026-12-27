import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../attachments.dart';
import '../strings/chat.dart';
import 'paste_naming.dart';

/// Window within which back-to-back `paste` + `beforeinput` events for the same
/// user keyboard gesture are deduplicated.
const _pasteDedupMs = 80;

/// Read files pasted (including Android Chrome / Gboard keyboard GIF paste via
/// `beforeinput` and inline HTML `data:` URIs) or dropped while the composer is
/// ready. Ordinary text paste is left to Flutter.
void Function() listenForImagePaste(
  bool Function() enabled,
  void Function(Future<List<OutgoingFile>>) onImages,
) {
  var lastPasteMs = 0;

  bool handleTransfer(
    web.Event event,
    web.DataTransfer? data, {
    required bool dedup,
  }) {
    if (data == null) return false;

    final files = _extractFiles(data);
    if (files.isNotEmpty) {
      final now = DateTime.now().millisecondsSinceEpoch;
      event.preventDefault();
      if (dedup && now - lastPasteMs < _pasteDedupMs) return true;
      if (dedup) lastPasteMs = now;
      onImages(_readFiles(files));
      return true;
    }

    // Fallback: some mobile keyboards (e.g. Gboard/Samsung on Android Chrome)
    // supply pasted GIFs/stickers as `<img src="data:image/...;base64,...">` in `text/html`.
    // Strictly decode `data:` URIs only — never fetch remote http(s) URLs.
    final html = data.getData('text/html');
    if (html.isEmpty) return false;

    final List<({String mime, Uint8List bytes})> inlineImages;
    try {
      inlineImages = extractDataUriImagesFromHtml(html);
    } on ApiException catch (e) {
      final now = DateTime.now().millisecondsSinceEpoch;
      event.preventDefault();
      if (dedup && now - lastPasteMs < _pasteDedupMs) return true;
      if (dedup) lastPasteMs = now;
      onImages(Future<List<OutgoingFile>>.error(e));
      return true;
    }
    if (inlineImages.isEmpty) return false;

    final now = DateTime.now().millisecondsSinceEpoch;
    event.preventDefault();
    if (dedup && now - lastPasteMs < _pasteDedupMs) return true;
    if (dedup) lastPasteMs = now;
    onImages(_prepareInlineImages(inlineImages));
    return true;
  }

  final pasteListener = ((web.Event raw) {
    if (!enabled()) return;
    if (!raw.isA<web.ClipboardEvent>()) return;
    final event = raw as web.ClipboardEvent;
    handleTransfer(event, event.clipboardData, dedup: true);
  }).toJS;

  final beforeInputListener = ((web.Event raw) {
    if (!enabled()) return;
    if (!raw.isA<web.InputEvent>()) return;
    final event = raw as web.InputEvent;
    final data = event.dataTransfer;
    if (data == null) return;
    handleTransfer(event, data, dedup: true);
  }).toJS;

  final dragOverListener = ((web.Event raw) {
    if (!enabled()) return;
    if (!raw.isA<web.DragEvent>()) return;
    final event = raw as web.DragEvent;
    final data = event.dataTransfer;
    if (data != null && _hasDraggedFiles(data)) {
      event.preventDefault();
      data.dropEffect = 'copy';
    }
  }).toJS;

  final dropListener = ((web.Event raw) {
    if (!enabled()) return;
    if (!raw.isA<web.DragEvent>()) return;
    final event = raw as web.DragEvent;
    handleTransfer(event, event.dataTransfer, dedup: false);
  }).toJS;

  web.document.addEventListener('paste', pasteListener, true.toJS);
  web.document.addEventListener('beforeinput', beforeInputListener, true.toJS);
  web.document.addEventListener('dragover', dragOverListener, true.toJS);
  web.document.addEventListener('drop', dropListener, true.toJS);

  return () {
    web.document.removeEventListener('paste', pasteListener, true.toJS);
    web.document.removeEventListener('beforeinput', beforeInputListener, true.toJS);
    web.document.removeEventListener('dragover', dragOverListener, true.toJS);
    web.document.removeEventListener('drop', dropListener, true.toJS);
  };
}

List<web.File> _extractFiles(web.DataTransfer data) {
  final files = <web.File>[];
  final items = data.items;
  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    if (item.kind == 'file') {
      final file = item.getAsFile();
      if (file != null && file.size > 0) files.add(file);
    }
  }
  if (files.isEmpty) {
    final list = data.files;
    for (var i = 0; i < list.length; i++) {
      final file = list.item(i);
      if (file != null && file.size > 0) files.add(file);
    }
  }
  return files;
}

bool _hasDraggedFiles(web.DataTransfer data) {
  final types = data.types.toDart;
  for (final t in types) {
    if (t.toDart == 'Files') return true;
  }
  final items = data.items;
  for (var i = 0; i < items.length; i++) {
    if (items[i].kind == 'file') return true;
  }
  return data.files.length > 0;
}

Future<List<OutgoingFile>> _readFiles(List<web.File> files) async {
  final valid = [
    for (final file in files)
      if (file.size > 0) file,
  ];
  if (valid.isEmpty) return const [];
  if (valid.length > maxAttachmentsPerMessage) {
    throw ApiException(0, ChatStrings.tooManyAttachments);
  }
  // Sizes come from the clipboard metadata: reject an oversized batch before reading any file.
  for (final file in valid) {
    if (file.size > maxAttachmentBytes) {
      throw ApiException(0, ChatStrings.fileTooLarge);
    }
  }
  final result = <OutgoingFile>[];
  for (final file in valid) {
    final bytes = (await file.arrayBuffer().toDart).toDart.asUint8List();
    if (bytes.isEmpty) continue;
    final info = pastedFileInfo(rawType: file.type, rawName: file.name, bytes: bytes);
    result.add(await prepareOutgoingFile(info.name, bytes, mime: info.mime));
  }
  return result;
}

Future<List<OutgoingFile>> _prepareInlineImages(
  List<({String mime, Uint8List bytes})> images,
) async {
  if (images.length > maxAttachmentsPerMessage) {
    throw ApiException(0, ChatStrings.tooManyAttachments);
  }
  final result = <OutgoingFile>[];
  for (final img in images) {
    if (img.bytes.isEmpty) continue;
    if (img.bytes.length > maxAttachmentBytes) {
      throw ApiException(0, ChatStrings.fileTooLarge);
    }
    final info = pastedFileInfo(rawType: img.mime, rawName: '', bytes: img.bytes);
    result.add(await prepareOutgoingFile(info.name, img.bytes, mime: info.mime));
  }
  return result;
}
