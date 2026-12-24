import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/ui/chat/paste_naming.dart';

final _gif = Uint8List.fromList([...utf8.encode('GIF89a'), 1, 2, 3]);
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAFElEQVR4nGP4z8DAAMb//0MZBDkA+EkT7YP5CsUAAAAASUVORK5CYII=',
);
final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2]);
final _webp = Uint8List.fromList([...utf8.encode('RIFF'), 0, 0, 0, 0, ...utf8.encode('WEBP')]);
final _pdf = Uint8List.fromList(utf8.encode('%PDF-1.4\n% fixture\n'));
final _unknown = Uint8List.fromList(utf8.encode('not a known file'));

void main() {
  group('pasted file MIME', () {
    test('keeps a specific clipboard type when the name is empty', () {
      final info = pastedFileInfo(rawType: 'image/png', rawName: '', bytes: _pdf);
      expect(info.mime, 'image/png');
      expect(info.name, 'image.png');

      final video = pastedFileInfo(rawType: 'video/mp4', rawName: '', bytes: _unknown);
      expect(video.mime, 'video/mp4');
      expect(video.name, 'video.mp4');
    });

    test('ignores type parameters and case on a specific clipboard type', () {
      final info = pastedFileInfo(
        rawType: 'IMAGE/SVG+XML; charset=utf-8',
        rawName: '',
        bytes: _unknown,
      );
      expect(info.mime, 'image/svg+xml');
      expect(info.name, 'image.svg');
    });

    test('sniffs GIF, PNG, JPEG, WebP and PDF when type and name are empty', () {
      for (final (bytes, mime, name) in [
        (_gif, 'image/gif', 'image.gif'),
        (_png, 'image/png', 'image.png'),
        (_jpeg, 'image/jpeg', 'image.jpg'),
        (_webp, 'image/webp', 'image.webp'),
        (_pdf, 'application/pdf', 'file.pdf'),
      ]) {
        final info = pastedFileInfo(rawType: '', rawName: '', bytes: bytes);
        expect(info.mime, mime);
        expect(info.name, name);
      }
    });

    test('prefers a non-empty name when the clipboard type is empty', () {
      // The name wins over bytes that would sniff as something else.
      final byName = pastedFileInfo(rawType: '', rawName: 'photo.jpg', bytes: _gif);
      expect(byName.mime, 'image/jpeg');
      expect(byName.name, 'photo.jpg');

      // An unknown extension falls back to the bytes, keeping the original name.
      final byBytes = pastedFileInfo(rawType: '', rawName: 'clipboard blob', bytes: _png);
      expect(byBytes.mime, 'image/png');
      expect(byBytes.name, 'clipboard blob');
    });

    test('sniffs bytes when the clipboard type is generic', () {
      for (final (bytes, mime, name) in [
        (_gif, 'image/gif', 'image.gif'),
        (_png, 'image/png', 'image.png'),
        (_jpeg, 'image/jpeg', 'image.jpg'),
        (_webp, 'image/webp', 'image.webp'),
        (_pdf, 'application/pdf', 'file.pdf'),
      ]) {
        final info = pastedFileInfo(
          rawType: 'application/octet-stream',
          rawName: '',
          bytes: bytes,
        );
        expect(info.mime, mime);
        expect(info.name, name);
      }

      final named = pastedFileInfo(
        rawType: 'application/octet-stream',
        rawName: 'pasted file',
        bytes: _png,
      );
      expect(named.mime, 'image/png');
      expect(named.name, 'pasted file');
    });

    test('unknown bytes and a generic or empty type become file.bin', () {
      final empty = pastedFileInfo(rawType: '', rawName: '', bytes: _unknown);
      expect(empty.mime, 'application/octet-stream');
      expect(empty.name, 'file.bin');

      final generic = pastedFileInfo(
        rawType: 'application/octet-stream',
        rawName: '   ',
        bytes: _unknown,
      );
      expect(generic.mime, 'application/octet-stream');
      expect(generic.name, 'file.bin');
    });
  });

  group('safe names for MIME types', () {
    test('maps svg, video, audio, text and archive types to plain names', () {
      expect(safeNameForMime('image/svg+xml'), 'image.svg');
      expect(safeNameForMime('video/mp4'), 'video.mp4');
      expect(safeNameForMime('video/webm'), 'video.webm');
      expect(safeNameForMime('audio/mpeg'), 'audio.mp3');
      expect(safeNameForMime('text/plain'), 'file.txt');
      expect(safeNameForMime('text/markdown'), 'file.md');
      expect(safeNameForMime('application/zip'), 'file.zip');
      expect(safeNameForMime('application/octet-stream'), 'file.bin');
      expect(safeNameForMime(''), 'file.bin');
    });

    test('cleans parameters, case and unsafe subtype characters', () {
      expect(safeNameForMime('IMAGE/SVG+XML; charset=utf-8'), 'image.svg');
      expect(safeNameForMime('audio/mpeg; codecs=mp3'), 'audio.mp3');
      expect(safeNameForMime('image/x-weird+thing'), 'image.xweirdthing');
    });
  });
}
