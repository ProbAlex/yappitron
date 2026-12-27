// What kind of file an attachment is, and whether its bytes are readable text.
//
// The file NAME decides how a file is shown (its last extension, so `evil.md.exe` is an
// executable). The sender's MIME type is only a hint for text/* files. Bytes are checked
// before text is shown, so a file that only claims to be text is shown as a file.

import 'dart:convert';
import 'dart:typed_data';

import '../../state/models.dart';

/// How a file is displayed.
enum MediaKind { image, video, markdown, text, file }

const _imageExts = {'png', 'jpg', 'jpeg', 'jfif', 'gif', 'webp', 'bmp', 'avif', 'heic'};
const _videoExts = {'mp4', 'm4v', 'webm', 'mov', 'mkv', 'avi', 'ogv'};
const _markdownExts = {'md', 'markdown'};
const _textExts = {
  'txt',
  'log',
  'json',
  'csv',
  'tsv',
  'yaml',
  'yml',
  'toml',
  'ini',
  'cfg',
  'conf',
  'xml',
  'html',
  'css',
  'js',
  'ts',
  'py',
  'dart',
  'rs',
  'go',
  'java',
  'kt',
  'c',
  'h',
  'cpp',
  'hpp',
  'sh',
  'sql',
  'diff',
  'patch',
  'env',
  'properties',
  'gitignore',
};

/// The extension after the last dot, lower-cased. Empty when there is none (or only a leading
/// dot, as in `.bashrc`).
String extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return '';
  return name.substring(dot + 1).toLowerCase();
}

/// `.env`, `.env.local`, `prod.env`: environment files are plain text.
bool _isEnvName(String name) {
  final lower = name.toLowerCase();
  return lower == '.env' || lower.startsWith('.env.') || lower.endsWith('.env');
}

/// True for names that look like JSON (the only text type that is pretty-printed).
bool isJsonName(String name) => extensionOf(name) == 'json';

/// Classify by name first. Unknown names are files, whatever their MIME type says.
MediaKind classifyAttachment(String name, String mime) {
  final ext = extensionOf(name);
  if (_isEnvName(name)) return MediaKind.text;
  if (_imageExts.contains(ext)) return MediaKind.image;
  if (_videoExts.contains(ext)) return MediaKind.video;
  if (_markdownExts.contains(ext)) return MediaKind.markdown;
  if (_textExts.contains(ext)) return MediaKind.text;
  // A name with no known extension: the type is the only hint. Text is checked again from its
  // bytes before it is shown (see [textPreview]).
  if (ext.isEmpty) {
    // With no extension at all, the sender's type is the only hint. Images and video are still
    // decoded by the platform, so a wrong type fails to show instead of running anything.
    final m = mime.toLowerCase();
    if (m.startsWith('image/') && m != 'image/svg+xml') return MediaKind.image;
    if (m.startsWith('video/')) return MediaKind.video;
    if (m.startsWith('text/')) return MediaKind.text;
  }
  return MediaKind.file;
}

/// Whether an attachment should be shown as text (its name or type suggests it, the bytes still
/// have to agree).
bool isTextCandidate(Attachment a) {
  final k = classifyAttachment(a.name, a.mime);
  return k == MediaKind.markdown || k == MediaKind.text;
}

/// Most text shown in a full reader preview. Bigger files show their first part.
const kTextPreviewBytes = 200 * 1024;

/// Maximum text decoded inline inside a scrolling chat card (~16 KB); full reader uses [kTextPreviewBytes].
const kInlineDocumentPreviewBytes = 16 * 1024;

/// What a text preview shows: the decoded text, whether the file was longer than the preview,
/// and whether it is pretty-printed JSON.
class TextPreview {
  const TextPreview(this.text, {this.truncated = false, this.pretty = false});
  final String text;
  final bool truncated;
  final bool pretty;
}

/// The text to show for [bytes], or null when they are not text (a NUL byte, or bytes that are
/// not valid UTF-8). Only the first [limit] bytes are decoded. The cut never splits a UTF-8
/// character, so a valid file is not mistaken for binary because of where the preview ends.
TextPreview? textPreview(Uint8List bytes, {required String name, int limit = kTextPreviewBytes}) {
  final truncated = bytes.length > limit;
  var end = truncated ? limit : bytes.length;
  if (truncated) {
    // bytes[end] is the first byte NOT shown. If it is a continuation byte, the character that
    // was cut started earlier: back up to where it starts.
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
  }
  final slice = Uint8List.sublistView(bytes, 0, end);
  if (slice.contains(0)) return null;
  final String text;
  try {
    text = utf8.decode(slice, allowMalformed: false);
  } on FormatException {
    return null;
  }
  if (!truncated && isJsonName(name)) {
    try {
      final pretty = const JsonEncoder.withIndent('  ').convert(jsonDecode(text));
      return TextPreview(pretty, pretty: true);
    } on FormatException {
      // Not valid JSON after all: show it as it is.
    }
  }
  return TextPreview(text, truncated: truncated);
}
