import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../attachments.dart';
import '../strings/chat.dart';
import '../strings/media.dart';
import 'paste_naming.dart';

/// Window within which back-to-back `paste` + `beforeinput` events for the same
/// user keyboard gesture are deduplicated.
const _pasteDedupMs = 120;

/// Preferred image MIME order when reading a [web.ClipboardItem], so animated
/// formats (GIF/WebP) are never downgraded to a static PNG fallback.
const _preferredClipboardImageMimes = <String>[
  'image/gif',
  'image/webp',
  'image/jpeg',
  'image/png',
];

/// True when the browser runs in a secure context and exposes `navigator.clipboard.read`.
bool get clipboardReadSupported {
  if (!web.window.isSecureContext) return false;
  final nav = web.window.navigator as JSObject;
  if (!nav.hasProperty('clipboard'.toJS).toDart) return false;
  final clipboard = nav.getProperty<JSAny?>('clipboard'.toJS);
  if (clipboard == null || !clipboard.isA<JSObject>()) return false;
  final readFn = (clipboard as JSObject).getProperty<JSAny?>('read'.toJS);
  return readFn != null && readFn.typeofEquals('function');
}

String? _jsErrorName(Object error) {
  try {
    final name = (error as JSObject)['name'];
    return name.isA<JSString>() ? (name as JSString).toDart : null;
  } catch (_) {
    return null;
  }
}

bool _isClipboardPermissionError(Object error) {
  final name = _jsErrorName(error);
  if (name == 'NotAllowedError' || name == 'SecurityError') return true;
  final text = error.toString();
  return text.contains('NotAllowedError') || text.contains('SecurityError');
}

String? _pickPreferredClipboardImageMime(List<String> types) {
  for (final preferred in _preferredClipboardImageMimes) {
    for (final raw in types) {
      final norm = raw.split(';').first.trim().toLowerCase();
      if (norm == preferred || (preferred == 'image/jpeg' && norm == 'image/jpg')) {
        return raw;
      }
    }
  }
  for (final raw in types) {
    final norm = raw.split(';').first.trim().toLowerCase();
    if (norm.startsWith('image/') && norm != 'image/svg+xml' && !norm.endsWith('/*')) {
      return raw;
    }
  }
  return null;
}

/// Reads images or GIFs from the system clipboard via the async Clipboard API.
/// Must be called directly from a tap handler so browser user activation is preserved.
Future<List<OutgoingFile>> readClipboardImages() async {
  if (!clipboardReadSupported) {
    throw ApiException(0, MediaStrings.clipboardPermissionDenied);
  }
  final web.ClipboardItems rawItems;
  try {
    rawItems = await web.window.navigator.clipboard.read().toDart;
  } on ApiException {
    rethrow;
  } catch (e) {
    if (_isClipboardPermissionError(e)) {
      throw ApiException(0, MediaStrings.clipboardPermissionDenied);
    }
    final name = _jsErrorName(e);
    if (name == 'NotFoundError' || name == 'DataError') {
      throw ApiException(0, MediaStrings.clipboardNoImage);
    }
    throw ApiException(0, ChatStrings.couldNotAttach);
  }

  final result = <OutgoingFile>[];
  for (final item in rawItems.toDart) {
    if (result.length >= maxAttachmentsPerMessage) break;
    final types = [for (final t in item.types.toDart) t.toDart];
    final directType = _pickPreferredClipboardImageMime(types);
    if (directType != null) {
      final web.Blob blob;
      try {
        blob = await item.getType(directType).toDart;
      } catch (e) {
        if (_isClipboardPermissionError(e)) {
          throw ApiException(0, MediaStrings.clipboardPermissionDenied);
        }
        continue;
      }
      if (blob.size <= 0) continue;
      if (blob.size > maxAttachmentBytes) {
        throw ApiException(0, ChatStrings.fileTooLarge);
      }
      final bytes = (await blob.arrayBuffer().toDart).toDart.asUint8List();
      if (bytes.isEmpty) continue;
      final info = pastedFileInfo(
        rawType: directType.isNotEmpty ? directType : blob.type,
        rawName: '',
        bytes: bytes,
      );
      result.add(await prepareOutgoingFile(info.name, bytes, mime: info.mime));
      continue;
    }

    String? htmlType;
    for (final raw in types) {
      if (raw.split(';').first.trim().toLowerCase() == 'text/html') {
        htmlType = raw;
        break;
      }
    }
    if (htmlType == null) continue;
    final web.Blob htmlBlob;
    try {
      htmlBlob = await item.getType(htmlType).toDart;
    } catch (e) {
      if (_isClipboardPermissionError(e)) {
        throw ApiException(0, MediaStrings.clipboardPermissionDenied);
      }
      continue;
    }
    final html = (await htmlBlob.text().toDart).toDart;
    if (html.isEmpty) continue;

    final inlineImages = extractDataUriImagesFromHtml(html);
    for (final img in inlineImages) {
      if (result.length >= maxAttachmentsPerMessage) break;
      if (img.bytes.isEmpty) continue;
      if (img.bytes.length > maxAttachmentBytes) {
        throw ApiException(0, ChatStrings.fileTooLarge);
      }
      final info = pastedFileInfo(rawType: img.mime, rawName: '', bytes: img.bytes);
      result.add(await prepareOutgoingFile(info.name, img.bytes, mime: info.mime));
    }
    if (result.length < maxAttachmentsPerMessage) {
      final blobUrls = extractSameOriginBlobUrlsFromHtml(html, web.window.location.origin);
      if (blobUrls.isNotEmpty) {
        result.addAll(
          await _readSameOriginBlobUrls(
            blobUrls,
            limit: maxAttachmentsPerMessage - result.length,
          ),
        );
      }
    }
  }

  if (result.isEmpty) {
    throw ApiException(0, MediaStrings.clipboardNoImage);
  }
  return result;
}

/// Read files pasted (including Android Chrome / Gboard keyboard GIF paste via
/// `beforeinput`, inline HTML `data:` URIs, and same-origin `blob:` URLs) or
/// dropped while the composer is ready. Ordinary text paste is left to Flutter.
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
    // supply pasted GIFs/stickers as `<img src="data:image/...;base64,...">` or
    // same-origin `blob:` URLs in `text/html`. Never fetch remote http(s) URLs.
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
    final blobUrls = extractSameOriginBlobUrlsFromHtml(html, web.window.location.origin);
    if (inlineImages.isEmpty && blobUrls.isEmpty) return false;

    final now = DateTime.now().millisecondsSinceEpoch;
    event.preventDefault();
    if (dedup && now - lastPasteMs < _pasteDedupMs) return true;
    if (dedup) lastPasteMs = now;
    onImages(_prepareHtmlImages(inlineImages, blobUrls));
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

Future<List<OutgoingFile>> _prepareHtmlImages(
  List<({String mime, Uint8List bytes})> inlineImages,
  List<String> blobUrls,
) async {
  final result = await _prepareInlineImages(inlineImages);
  if (blobUrls.isNotEmpty && result.length < maxAttachmentsPerMessage) {
    result.addAll(
      await _readSameOriginBlobUrls(
        blobUrls,
        limit: maxAttachmentsPerMessage - result.length,
      ),
    );
  }
  return result;
}

Future<List<OutgoingFile>> _readSameOriginBlobUrls(
  List<String> urls, {
  int limit = maxAttachmentsPerMessage,
}) async {
  final origin = web.window.location.origin;
  if (origin.isEmpty || origin == 'null') return const [];
  final prefix = 'blob:$origin/';
  final result = <OutgoingFile>[];
  for (final url in urls) {
    if (result.length >= limit) break;
    if (!url.startsWith(prefix)) continue;
    final web.Response response;
    try {
      response = await web.window.fetch(url.toJS).toDart;
    } catch (_) {
      continue;
    }
    if (!response.ok) continue;
    final blob = await response.blob().toDart;
    if (blob.size <= 0) continue;
    if (blob.size > maxAttachmentBytes) {
      throw ApiException(0, ChatStrings.fileTooLarge);
    }
    final bytes = (await blob.arrayBuffer().toDart).toDart.asUint8List();
    if (bytes.isEmpty) continue;
    final info = pastedFileInfo(rawType: blob.type, rawName: '', bytes: bytes);
    if (!info.mime.startsWith('image/') || info.mime == 'image/svg+xml') {
      continue;
    }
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
