// The MIME type and safe name for a file pasted from the clipboard, decided from the clipboard's
// own type and name and, only when needed, the bytes themselves. Pure Dart so it can be tested
// without the web clipboard API.

import 'dart:typed_data';

import '../../state/mime.dart';

/// The type used when neither the clipboard entry, the name nor the bytes identify the file.
const octetStreamMime = 'application/octet-stream';

/// The type and name chosen for a pasted file.
class PastedFileInfo {
  const PastedFileInfo({required this.mime, required this.name});

  final String mime;
  final String name;
}

bool _at(Uint8List b, int offset, String text) {
  if (offset < 0 || offset + text.length > b.length) return false;
  for (var i = 0; i < text.length; i++) {
    if (b[offset + i] != text.codeUnitAt(i)) return false;
  }
  return true;
}

/// The type the bytes themselves show, for files whose clipboard entry carries no usable type.
String mimeFromPastedBytes(Uint8List b) {
  if (_at(b, 0, 'GIF87a') || _at(b, 0, 'GIF89a')) return 'image/gif';
  if (b.length >= 8 && b[0] == 0x89 && _at(b, 1, 'PNG\r\n\x1a\n')) return 'image/png';
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return 'image/jpeg';
  if (_at(b, 0, 'RIFF') && _at(b, 8, 'WEBP')) return 'image/webp';
  if (_at(b, 0, '%PDF-')) return 'application/pdf';
  return octetStreamMime;
}

String _normalizeMime(String raw) {
  final type = raw.split(';').first.trim().toLowerCase();
  if (type == 'image/jpg') return 'image/jpeg';
  return type;
}

bool _isUnspecifiedMime(String type) {
  if (type.isEmpty || type == octetStreamMime || type == '*/*' || type.endsWith('/*')) {
    return true;
  }
  final slash = type.indexOf('/');
  return slash <= 0 || slash == type.length - 1;
}

/// The MIME type for a pasted file: the clipboard's own type when it is specific, else the name's
/// type when the clipboard left the type empty, else the bytes.
String pastedFileMime({required String rawType, required String rawName, required Uint8List bytes}) {
  final type = _normalizeMime(rawType);
  final name = rawName.trim();
  if (!_isUnspecifiedMime(type)) return type;
  if (type.isEmpty && name.isNotEmpty) {
    final byName = mimeForName(name);
    if (byName != octetStreamMime) return byName;
  }
  final byBytes = mimeFromPastedBytes(bytes);
  if (byBytes != octetStreamMime) return byBytes;
  if (name.isNotEmpty) {
    final byName = mimeForName(name);
    if (byName != octetStreamMime) return byName;
  }
  return octetStreamMime;
}

const _knownNames = {
  'image/gif': 'image.gif',
  'image/png': 'image.png',
  'image/jpeg': 'image.jpg',
  'image/jpg': 'image.jpg',
  'image/webp': 'image.webp',
  'image/svg+xml': 'image.svg',
  'image/bmp': 'image.bmp',
  'image/heic': 'image.heic',
  'image/heif': 'image.heif',
  'image/avif': 'image.avif',
  'application/pdf': 'file.pdf',
  'application/zip': 'file.zip',
  'application/json': 'file.json',
  'text/plain': 'file.txt',
  'text/markdown': 'file.md',
  'text/csv': 'file.csv',
  'video/mp4': 'video.mp4',
  'video/webm': 'video.webm',
  'video/quicktime': 'video.mov',
  'video/x-matroska': 'video.mkv',
  'video/x-msvideo': 'video.avi',
  'audio/mpeg': 'audio.mp3',
  'audio/mp4': 'audio.m4a',
  'audio/aac': 'audio.aac',
  'audio/ogg': 'audio.ogg',
  'audio/wav': 'audio.wav',
  'audio/x-wav': 'audio.wav',
  'audio/flac': 'audio.flac',
};

/// A plain, safe name when the clipboard file has none.
String safeNameForMime(String mime) {
  final type = mime.split(';').first.trim().toLowerCase();
  final known = _knownNames[type];
  if (known != null) return known;
  if (type.isEmpty || type == octetStreamMime) return 'file.bin';
  final slash = type.indexOf('/');
  final subtype = slash >= 0 ? type.substring(slash + 1) : '';
  final clean = subtype.replaceAll(RegExp(r'[^a-z0-9]+'), '');
  if (clean.isEmpty || clean == 'octetstream') return 'file.bin';
  return type.startsWith('image/') ? 'image.$clean' : 'file.$clean';
}

/// The name for a pasted file: the clipboard's name when it has one, else a safe name from [mime].
String pastedFileName({required String rawName, required String mime}) {
  final name = rawName.trim();
  return name.isNotEmpty ? name : safeNameForMime(mime);
}

/// Decide both the MIME type and name for a pasted clipboard file.
PastedFileInfo pastedFileInfo({required String rawType, required String rawName, required Uint8List bytes}) {
  final mime = pastedFileMime(rawType: rawType, rawName: rawName, bytes: bytes);
  return PastedFileInfo(mime: mime, name: pastedFileName(rawName: rawName, mime: mime));
}
