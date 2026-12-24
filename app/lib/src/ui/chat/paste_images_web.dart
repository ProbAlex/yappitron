import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../attachments.dart';
import '../strings/chat.dart';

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

bool _at(Uint8List b, int offset, String text) {
  if (offset < 0 || offset + text.length > b.length) return false;
  for (var i = 0; i < text.length; i++) {
    if (b[offset + i] != text.codeUnitAt(i)) return false;
  }
  return true;
}

/// The type the bytes themselves show, for files whose clipboard entry carries no type or name.
String _mimeFromBytes(Uint8List b) {
  if (_at(b, 0, 'GIF87a') || _at(b, 0, 'GIF89a')) return 'image/gif';
  if (b.length >= 8 && b[0] == 0x89 && _at(b, 1, 'PNG\r\n\x1a\n')) return 'image/png';
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return 'image/jpeg';
  if (_at(b, 0, 'RIFF') && _at(b, 8, 'WEBP')) return 'image/webp';
  if (_at(b, 0, '%PDF-')) return 'application/pdf';
  return 'application/octet-stream';
}

const _knownNames = {
  'image/gif': 'image.gif',
  'image/png': 'image.png',
  'image/jpeg': 'image.jpg',
  'image/jpg': 'image.jpg',
  'image/webp': 'image.webp',
  'application/pdf': 'file.pdf',
  'text/plain': 'file.txt',
  'text/markdown': 'file.md',
  'video/mp4': 'video.mp4',
  'video/webm': 'video.webm',
  'audio/mpeg': 'audio.mp3',
  'application/zip': 'file.zip',
};

/// A plain, safe name when the clipboard file has none.
String _safeNameFor(String mime) {
  final type = mime.split(';').first.trim().toLowerCase();
  final known = _knownNames[type];
  if (known != null) return known;
  final slash = type.indexOf('/');
  final subtype = slash >= 0 ? type.substring(slash + 1) : '';
  final clean = subtype.replaceAll(RegExp(r'[^a-z0-9]+'), '');
  final ext = clean.isEmpty || clean == 'octetstream' ? 'bin' : clean;
  return type.startsWith('image/') ? 'image.$ext' : 'file.$ext';
}

Future<List<OutgoingFile>> _readFiles(List<web.File> files) async {
  if (files.length > maxAttachmentsPerMessage) throw ApiException(0, ChatStrings.tooManyAttachments);
  final result = <OutgoingFile>[];
  for (final file in files) {
    if (file.size > maxAttachmentBytes) throw ApiException(0, ChatStrings.fileTooLarge);
    final bytes = (await file.arrayBuffer().toDart).toDart.asUint8List();
    final rawType = file.type.split(';').first.trim().toLowerCase();
    final rawName = file.name.trim();
    final mime = rawType.isEmpty || rawName.isEmpty ? _mimeFromBytes(bytes) : rawType;
    final name = rawName.isEmpty ? _safeNameFor(mime) : rawName;
    result.add(await prepareOutgoingFile(name, bytes, mime: mime));
  }
  return result;
}
