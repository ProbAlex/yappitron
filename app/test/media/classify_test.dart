import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/ui/media/classify.dart';

Uint8List b(List<int> v) => Uint8List.fromList(v);

void main() {
  group('classifyAttachment (by name, mime only as a hint)', () {
    test('common kinds', () {
      expect(classifyAttachment('pixel.png', 'image/png'), MediaKind.image);
      expect(classifyAttachment('CLIP.MP4', 'video/mp4'), MediaKind.video);
      expect(classifyAttachment('readme.md', 'text/markdown'), MediaKind.markdown);
      expect(classifyAttachment('notes.markdown', 'text/plain'), MediaKind.markdown);
      expect(classifyAttachment('notes.txt', 'text/plain'), MediaKind.text);
      expect(classifyAttachment('data.json', 'application/json'), MediaKind.text);
      expect(classifyAttachment('.env', 'application/octet-stream'), MediaKind.text);
      expect(classifyAttachment('prod.env', 'application/octet-stream'), MediaKind.text);
      expect(classifyAttachment('report.pdf', 'application/pdf'), MediaKind.file);
    });

    test('a double extension is judged by the last one', () {
      expect(classifyAttachment('evil.md.exe', 'text/markdown'), MediaKind.file);
      expect(classifyAttachment('evil.md.exe', 'text/plain'), MediaKind.file);
      expect(classifyAttachment('photo.png.zip', 'image/png'), MediaKind.file);
      expect(classifyAttachment('notes.txt.zip', 'text/plain'), MediaKind.file);
      expect(classifyAttachment('script.sh.exe', 'text/plain'), MediaKind.file);
    });

    test('a claimed type does not make a file something else', () {
      expect(classifyAttachment('setup.exe', 'text/plain'), MediaKind.file);
      expect(classifyAttachment('run.bin', 'image/png'), MediaKind.file);
      expect(classifyAttachment('vector.svg', 'image/svg+xml'), MediaKind.file);
    });

    test('a name without an extension uses the type only for image, video and text', () {
      expect(classifyAttachment('preview', 'image/png'), MediaKind.image);
      expect(classifyAttachment('clip', 'video/webm'), MediaKind.video);
      expect(classifyAttachment('notes', 'text/plain'), MediaKind.text);
      expect(classifyAttachment('thing', 'application/x-msdownload'), MediaKind.file);
      expect(classifyAttachment('vector', 'image/svg+xml'), MediaKind.file);
    });

    test('a name that is only a dot or a leading dot has no extension', () {
      expect(extensionOf('.bashrc'), '');
      expect(extensionOf('trailing.'), '');
      expect(extensionOf('a.B'), 'b');
    });
  });

  group('textPreview (the bytes must agree)', () {
    test('plain UTF-8 text is shown as it is', () {
      final p = textPreview(b(utf8.encode('hello\nworld')), name: 'a.txt');
      expect(p?.text, 'hello\nworld');
      expect(p?.truncated, isFalse);
    });

    test('a NUL byte means a binary file', () {
      expect(textPreview(b([0x68, 0x69, 0x00, 0x21]), name: 'a.txt'), isNull);
    });

    test('bytes that are not valid UTF-8 mean a binary file', () {
      expect(textPreview(b([0x68, 0xFF, 0xFE]), name: 'a.txt'), isNull);
      expect(textPreview(b([0xC3]), name: 'a.txt'), isNull);
    });

    test('a long file shows its first 200 KB, and says so', () {
      final big = Uint8List(kTextPreviewBytes + 5000)..fillRange(0, kTextPreviewBytes + 5000, 0x61);
      final p = textPreview(big, name: 'log.txt');
      expect(p, isNotNull);
      expect(p!.truncated, isTrue);
      expect(utf8.encode(p.text).length, kTextPreviewBytes);
    });

    test('a multi-byte character cut by the limit does not make the file look binary', () {
      // Put a two-byte character so that it straddles the 200 KB boundary.
      final head = List<int>.filled(kTextPreviewBytes - 1, 0x61);
      final bytes = b([...head, ...utf8.encode('é€ok')]);
      final p = textPreview(bytes, name: 'log.txt');
      expect(p, isNotNull);
      expect(p!.truncated, isTrue);
      expect(p.text.endsWith('a'), isTrue, reason: 'the cut character is dropped, not broken');
    });

    test('valid JSON is pretty-printed; a truncated one is not', () {
      final p = textPreview(b(utf8.encode('{"a":1,"b":[2,3]}')), name: 'data.json');
      expect(p?.pretty, isTrue);
      expect(p?.text, contains('\n  "a": 1'));

      final broken = textPreview(b(utf8.encode('{"a":')), name: 'data.json');
      expect(broken?.pretty, isFalse);
      expect(broken?.text, '{"a":');
    });
  });
}
