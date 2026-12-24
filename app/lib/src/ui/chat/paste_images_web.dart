import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../attachments.dart';
import '../strings/chat.dart';

/// Read only images explicitly pasted while the composer is focused. Ordinary text paste stays with Flutter.
void Function() listenForImagePaste(bool Function() enabled, void Function(Future<List<OutgoingFile>>) onImages) {
  final listener = ((web.Event raw) {
    if (!enabled()) return;
    final event = raw as web.ClipboardEvent;
    final files = event.clipboardData?.files;
    final images = <web.File>[];
    for (var i = 0; files != null && i < files.length; i++) {
      final file = files.item(i);
      if (file != null && file.type.startsWith('image/')) images.add(file);
    }
    if (images.isEmpty) return;
    event.preventDefault();
    onImages(_readImages(images));
  }).toJS;
  web.document.addEventListener('paste', listener, true.toJS);
  return () => web.document.removeEventListener('paste', listener, true.toJS);
}

Future<List<OutgoingFile>> _readImages(List<web.File> images) async {
  if (images.length > maxAttachmentsPerMessage) throw ApiException(0, ChatStrings.tooManyPastedImages);
  final result = <OutgoingFile>[];
  for (final file in images) {
    if (file.size > maxAttachmentBytes) throw ApiException(0, ChatStrings.pastedImageTooLarge);
    final bytes = (await file.arrayBuffer().toDart).toDart.asUint8List();
    final suffix = file.type.split('/').last.replaceAll('jpeg', 'jpg');
    final name = file.name.isEmpty ? 'image.$suffix' : file.name;
    result.add(await prepareOutgoingFile(name, bytes, mime: file.type));
  }
  return result;
}
