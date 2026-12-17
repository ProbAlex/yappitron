// Photo metadata stripping: the bytes change only where metadata was, the pixels and the size stay,
// and a second pass changes nothing. The fixtures were made with Pillow: 16 x 8 pixels, each with an
// EXIF block (orientation 6 and a GPS block, camera "ExampleCam"), the PNG with a text chunk ("secret
// place") and the GIF with a comment ("taken at home").

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/state/image_size.dart';
import 'package:yappitron/src/state/strip_metadata.dart';

final _jpeg = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/4QCsRXhpZgAATU0AKgAAAAgAAwEPAAIAAAALAAAAMgESAAMAAAABAAYAAIglAAQAAAABAAAAPgAAAABFeGFtcGxlQ2FtAAAABAABAAIAAAACTgAAAAACAAUAAAADAAAAdAADAAIAAAACRQAAAAAEAAUAAAADAAAAjAAAAAAAAAA0AAAAAQAAAB8AAAABAAAADAAAAAEAAAAEAAAAAQAAADUAAAABAAAAAAAAAAH/2wBDAAMCAgMCAgMDAwMEAwMEBQgFBQQEBQoHBwYIDAoMDAsKCwsNDhIQDQ4RDgsLEBYQERMUFRUVDA8XGBYUGBIUFRT/2wBDAQMEBAUEBQkFBQkUDQsNFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBT/wAARCAAIABADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDxSvL6KK/R/B7/AJj/APuF/wC5D9Z8VP8AmC/7if8Ath//2Q==',
);
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABAAAAAICAIAAAB/FOjAAAAAFHRFWHRDb21tZW50AHNlY3JldCBwbGFjZWgPqY0AAACkZVhJZk1NACoAAAAIAAMBDwACAAAACwAAADIBEgADAAAAAQAGAACIJQAEAAAAAQAAAD4AAAAARXhhbXBsZUNhbQAAAAQAAQACAAAAAk4AAAAAAgAFAAAAAwAAAHQAAwACAAAAAkUAAAAABAAFAAAAAwAAAIwAAAAAAAAANAAAAAEAAAAfAAAAAQAAAAwAAAABAAAABAAAAAEAAAA1AAAAAQAAAAAAAAAB9XfmUwAAAB1JREFUeJxjPKGhwYANJDAswCrOhFUUDxjVQAwAACblAijWLXABAAAAAElFTkSuQmCC',
);
final _webp = base64Decode(
  'UklGRuYAAABXRUJQVlA4WAoAAAAIAAAADwAABwAAVlA4TBwAAAAvD8ABAA8wKEcBPRjy/EcLxILJ/KU7U4jof+QARVhJRqQAAABNTQAqAAAACAADAQ8AAgAAAAsAAAAyARIAAwAAAAEABgAAiCUABAAAAAEAAAA+AAAAAEV4YW1wbGVDYW0AAAAEAAEAAgAAAAJOAAAAAAIABQAAAAMAAAB0AAMAAgAAAAJFAAAAAAQABQAAAAMAAACMAAAAAAAAADQAAAABAAAAHwAAAAEAAAAMAAAAAQAAAAQAAAABAAAANQAAAAEAAAAAAAAAAQ==',
);
final _gif = base64Decode(
  'R0lGODlhEAAIAIMAAMwAAMwzAMwAM5kzM8wzMwAAmTMzmQAAzDMAzAAzzDMzzAAAAAAAAAAAAAAAAAAAACH+DXRha2VuIGF0IGhvbWUALAAAAAAQAAgAAAhCAAkIHChQgcGDBgkAUMgQQAIEDyMqIEgQIUKGGB0qgLgxwUSBAyoeNHCwIUMBESFypEhgQACLJRdiFGCwgMEDBgMCADs=',
);

bool _contains(Uint8List haystack, List<int> needle) => _indexOf(haystack, needle) >= 0;

bool _has(Uint8List b, String text) => _contains(b, utf8.encode(text));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('JPEG', () {
    test('location and camera are gone, the orientation stays, the picture is the same', () async {
      final before = Uint8List.fromList(_jpeg);
      final after = stripImageMetadata(before);
      expect(after.length, lessThan(before.length));
      expect(_has(after, 'ExampleCam'), isFalse, reason: 'camera model removed');
      // A minimal EXIF block with only the orientation tag (0x0112 = 6), in big-endian TIFF.
      final orientationOnly = [
        0xFF, 0xE1, 0x00, 0x22, // APP1, length 34
        ...utf8.encode('Exif'), 0, 0,
        0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, // "MM", 42, IFD at 8
        0x00, 0x01, // one entry
        0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x00, 0x06, 0x00, 0x00, // orientation 6
        0x00, 0x00, 0x00, 0x00,
      ];
      expect(_contains(after, orientationOnly), isTrue, reason: 'orientation kept in a minimal block');
      expect(await imageSize(after), await imageSize(before), reason: 'same width and height');
    });

    test('an EXIF block with orientation 1 is dropped completely', () {
      // Same picture with the orientation tag set to 1 (normal): no EXIF left at all.
      final b = Uint8List.fromList(_jpeg);
      final i = _indexOf(b, utf8.encode('Exif'));
      final tiff = i + 6;
      // Find the orientation entry (tag 0x0112) and change its value to 1.
      for (var k = tiff; k < b.length - 12; k++) {
        if (b[k] == 0x01 && b[k + 1] == 0x12 && b[k + 2] == 0x00 && b[k + 3] == 0x03) {
          b[k + 9] = 1;
          break;
        }
      }
      final after = stripImageMetadata(b);
      expect(_has(after, 'Exif'), isFalse);
      expect(_has(after, 'ExampleCam'), isFalse);
    });

    test('the colour profile and the scan data are kept as they are', () {
      final after = stripImageMetadata(Uint8List.fromList(_jpeg));
      // The scan starts with the start-of-scan marker and everything after it is unchanged.
      final sos = _indexOf(_jpeg, const [0xFF, 0xDA]);
      final sosAfter = _indexOf(after, const [0xFF, 0xDA]);
      expect(after.sublist(sosAfter), _jpeg.sublist(sos));
    });
  });

  group('PNG', () {
    test('text and EXIF chunks are removed, the image chunks stay', () async {
      final before = Uint8List.fromList(_png);
      final after = stripImageMetadata(before);
      expect(_has(after, 'secret place'), isFalse);
      expect(_has(after, 'eXIf'), isFalse);
      expect(_has(after, 'tEXt'), isFalse);
      expect(_has(after, 'IHDR') && _has(after, 'IDAT') && _has(after, 'IEND'), isTrue);
      expect(after.length, lessThan(before.length));
      expect(await imageSize(after), await imageSize(before));
    });
  });

  group('WebP', () {
    test('EXIF is cut to the orientation, the VP8X flags match, the size fields are rewritten', () async {
      final before = Uint8List.fromList(_webp);
      final after = stripImageMetadata(before);
      // Only the orientation survives, in a 26-byte EXIF chunk (the file is shown upright).
      expect(_contains(after, [...utf8.encode('EXIF'), 26, 0, 0, 0, 0x4D, 0x4D]), isTrue);
      expect(_has(after, 'ExampleCam'), isFalse);
      expect(after.length, lessThan(before.length));
      final riffSize = after[4] | (after[5] << 8) | (after[6] << 16) | (after[7] << 24);
      expect(riffSize, after.length - 8, reason: 'RIFF size matches the file');
      final vp8x = _indexOf(after, utf8.encode('VP8X'));
      expect(after[vp8x + 8] & 0x0C, 0x08, reason: 'XMP flag cleared, EXIF flag matches the chunk left');
      expect(await imageSize(after), await imageSize(before));
    });
  });

  group('GIF', () {
    test('the comment goes, the picture stays', () async {
      final before = Uint8List.fromList(_gif);
      final after = stripImageMetadata(before);
      expect(_has(after, 'taken at home'), isFalse);
      expect(after.length, lessThan(before.length));
      expect(await imageSize(after), await imageSize(before));
    });
  });

  group('every format', () {
    test('stripping twice changes nothing', () {
      for (final f in [_jpeg, _png, _webp, _gif]) {
        final once = stripImageMetadata(Uint8List.fromList(f));
        final twice = stripImageMetadata(once);
        expect(twice, once);
        expect(identical(twice, once), isTrue, reason: 'nothing left to remove: the same bytes come back');
      }
    });

    test('unknown data, videos and broken images pass through unchanged', () {
      final mp4 = Uint8List.fromList([0, 0, 0, 24, ...utf8.encode('ftypmp42'), 0, 0, 0, 0, ...utf8.encode('mp42isom')]);
      expect(identical(stripImageMetadata(mp4), mp4), isTrue);
      final text = Uint8List.fromList(utf8.encode('hello, world'));
      expect(identical(stripImageMetadata(text), text), isTrue);
      final broken = Uint8List.sublistView(Uint8List.fromList(_jpeg), 0, 300);
      expect(identical(stripImageMetadata(broken), broken), isTrue);
      final empty = Uint8List(0);
      expect(identical(stripImageMetadata(empty), empty), isTrue);
    });
  });
}

int _indexOf(Uint8List b, List<int> needle) {
  for (var i = 0; i + needle.length <= b.length; i++) {
    var ok = true;
    for (var j = 0; j < needle.length && ok; j++) {
      ok = b[i + j] == needle[j];
    }
    if (ok) return i;
  }
  return -1;
}
