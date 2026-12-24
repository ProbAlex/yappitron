import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../attachments.dart';
import '../strings/chat.dart';
import 'paste_naming.dart';

/// Read files pasted while the composer is ready (no focus needed, no modal on top). Ordinary text
/// paste is left to Flutter.
void Function() listenForImagePaste(bool Function() enabled, void Function(Future<List<OutgoingFile>>) onImages) {
  final listener = ((web.Event raw) {
    if (!enabled()) return;
    final event = raw as web.ClipboardEvent;
    final data = event.clipboardData;
    if (data == null) return;
    final files = <web.File>[];
    final items = data.items;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.kind == 'file') {
        final file = item.getAsFile();
        if (file != null) files.add(file);
      }
    }
    if (files.isEmpty) {
      final list = data.files;
      for (var i = 0; i < list.length; i++) {
        final file = list.item(i);
        if (file != null) files.add(file);
      }
    }
    if (files.isEmpty) return;
    event.preventDefault();
    onImages(_readFiles(files));
  }).toJS;
  web.document.addEventListener('paste', listener, true.toJS);
  return () => web.document.removeEventListener('paste', listener, true.toJS);
}

Future<List<OutgoingFile>> _readFiles(List<web.File> files) async {
  if (files.length > maxAttachmentsPerMessage) throw ApiException(0, ChatStrings.tooManyAttachments);
  // Sizes come from the clipboard metadata: reject an oversized batch before reading any file.
  for (final file in files) {
    if (file.size > maxAttachmentBytes) throw ApiException(0, ChatStrings.fileTooLarge);
  }
  final result = <OutgoingFile>[];
  for (final file in files) {
    final bytes = (await file.arrayBuffer().toDart).toDart.asUint8List();
    final info = pastedFileInfo(rawType: file.type, rawName: file.name, bytes: bytes);
    result.add(await prepareOutgoingFile(info.name, bytes, mime: info.mime));
  }
  return result;
}
