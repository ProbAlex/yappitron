// The photo decision table, the scale maths and the refusal path. The plan is pure; the refusal
// path runs preparePhoto with a fake encoder, so no browser is needed.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/photo_plan.dart';
import 'package:yappitron/src/state/photo_prepare.dart';
import 'package:yappitron/src/state/settings.dart';

Uint8List _b(List<int> bytes) => Uint8List.fromList(bytes);
Uint8List _ascii(String s) => Uint8List.fromList(s.codeUnits);

/// A PNG header (signature, IHDR with [colourType]) followed by [extraChunks] and an IEND.
Uint8List _png({int colourType = 2, List<String> extraChunks = const [], bool trailingIdat = true}) {
  final out = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  void chunk(String type, List<int> data) {
    final n = data.length;
    out.addAll([(n >> 24) & 0xff, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff]);
    out.addAll(type.codeUnits);
    out.addAll(data);
    out.addAll([0, 0, 0, 0]); // CRC: not checked by the plan
  }

  chunk('IHDR', [0, 0, 0, 4, 0, 0, 0, 4, 8, colourType, 0, 0, 0]);
  for (final c in extraChunks) {
    chunk(c, c == 'tRNS' ? [0] : []);
  }
  if (trailingIdat) chunk('IDAT', [0]);
  chunk('IEND', []);
  return _b(out);
}

/// A WebP with a VP8X header; [flags] is its flags byte.
Uint8List _webpVp8x(int flags) => _b([
  ...'RIFF'.codeUnits,
  0,
  0,
  0,
  0,
  ...'WEBP'.codeUnits,
  ...'VP8X'.codeUnits,
  10,
  0,
  0,
  0,
  flags,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
]);

void main() {
  group('sniffPhotoFormat (from the bytes only)', () {
    test('recognises each format by its first bytes', () {
      expect(sniffPhotoFormat(_b([0xFF, 0xD8, 0xFF, 0xE0])), PhotoFormat.jpeg);
      expect(sniffPhotoFormat(_png()), PhotoFormat.png);
      expect(sniffPhotoFormat(_webpVp8x(0)), PhotoFormat.webp);
      expect(sniffPhotoFormat(_ascii('GIF89a......')), PhotoFormat.gif);
      expect(sniffPhotoFormat(_b([0, 0, 0, 24, ...'ftypheic'.codeUnits, 0, 0, 0, 0])), PhotoFormat.heif);
      expect(sniffPhotoFormat(_b([0, 0, 0, 24, ...'ftypmif1'.codeUnits, 0, 0, 0, 0])), PhotoFormat.heif);
      expect(sniffPhotoFormat(_b([0, 0, 0, 24, ...'ftypavif'.codeUnits, 0, 0, 0, 0])), PhotoFormat.avif);
      expect(sniffPhotoFormat(_b([...'II*\x00'.codeUnits, 8, 0, 0, 0])), PhotoFormat.tiff);
      expect(
        sniffPhotoFormat(_b([...'MM\x00*'.codeUnits, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])),
        PhotoFormat.tiff,
      );
      expect(sniffPhotoFormat(_b([...'BM'.codeUnits, ...List.filled(20, 0)])), PhotoFormat.bmp);
      expect(sniffPhotoFormat(_ascii('<?xml version="1.0"?><svg xmlns="x"></svg>')), PhotoFormat.svg);
    });

    test('an mp4 or mov container is not a photo, and junk is other', () {
      expect(sniffPhotoFormat(_b([0, 0, 0, 24, ...'ftypisom'.codeUnits, 0, 0, 0, 0])), PhotoFormat.other);
      expect(sniffPhotoFormat(_b([0, 0, 0, 24, ...'ftypqt  '.codeUnits, 0, 0, 0, 0])), PhotoFormat.other);
      expect(sniffPhotoFormat(_ascii('not a photo at all')), PhotoFormat.other);
      expect(sniffPhotoFormat(Uint8List(0)), PhotoFormat.other);
    });
  });

  group('planPhoto', () {
    PhotoPlan plan(
      PhotoFormat format, {
      String name = 'x',
      String mime = 'application/octet-stream',
      bool canConvert = true,
      bool strip = true,
      PhotoQuality quality = PhotoQuality.standard,
      bool hasAlpha = false,
      bool animated = false,
    }) => planPhoto(
      format: format,
      name: name,
      mime: mime,
      canConvert: canConvert,
      strip: strip,
      quality: quality,
      hasAlpha: hasAlpha,
      animated: animated,
    );

    bool reencodes(PhotoPlan p, {required bool png, int? maxEdge, int? maxArea}) =>
        p is ReencodePhoto && p.png == png && p.maxEdge == maxEdge && p.maxArea == maxArea;

    test('HEIC, HEIF, AVIF and TIFF become JPEG on the web, at either quality', () {
      for (final f in [PhotoFormat.heif, PhotoFormat.avif, PhotoFormat.tiff]) {
        expect(reencodes(plan(f, canConvert: true), png: false, maxEdge: 2560), isTrue, reason: '$f standard');
        expect(
          reencodes(plan(f, canConvert: true, quality: PhotoQuality.original), png: false, maxArea: originalMaxArea),
          isTrue,
          reason: '$f original',
        );
        expect(
          reencodes(plan(f, canConvert: true, strip: false), png: false, maxEdge: 2560),
          isTrue,
          reason: '$f no strip',
        );
      }
    });

    test('HEIC is refused on the native apps, which cannot strip it', () {
      final p = plan(PhotoFormat.heif, canConvert: false);
      expect(p, isA<RefusePhoto>());
      expect((p as RefusePhoto).reason, PhotoRefuseReason.unsupportedFormat);
    });

    test('a file named like a HEIC whose bytes match nothing is tried on the web, refused natively', () {
      expect(
        reencodes(plan(PhotoFormat.other, name: 'photo.heic', mime: 'image/heic'), png: false, maxEdge: 2560),
        isTrue,
      );
      final native = plan(PhotoFormat.other, name: 'photo.heic', mime: 'image/heic', canConvert: false);
      expect(native, isA<RefusePhoto>());
    });

    test('documents, videos and other unknown files pass, whatever their name', () {
      expect(plan(PhotoFormat.other, name: 'clip.mp4', mime: 'video/mp4'), isA<PassPhoto>());
      expect(plan(PhotoFormat.other, name: 'notes.pdf', mime: 'application/pdf'), isA<PassPhoto>());
      expect(plan(PhotoFormat.other, name: 'data.bin'), isA<PassPhoto>());
    });

    test('GIF, SVG, animated WebP and APNG pass unchanged', () {
      expect(plan(PhotoFormat.gif, name: 'a.gif', mime: 'image/gif'), isA<PassPhoto>());
      expect(plan(PhotoFormat.svg, name: 'a.svg', mime: 'image/svg+xml'), isA<PassPhoto>());
      expect(plan(PhotoFormat.webp, animated: true), isA<PassPhoto>());
      expect(plan(PhotoFormat.png, animated: true), isA<PassPhoto>());
    });

    test('JPEG, PNG and static WebP are re-encoded on the web when metadata is stripped or the photo is scaled', () {
      expect(reencodes(plan(PhotoFormat.jpeg), png: false, maxEdge: 2560), isTrue);
      expect(reencodes(plan(PhotoFormat.webp), png: false, maxEdge: 2560), isTrue);
      expect(reencodes(plan(PhotoFormat.png), png: false, maxEdge: 2560), isTrue);
      // Keeping metadata and the original size: the file is sent exactly as it is.
      expect(plan(PhotoFormat.jpeg, strip: false, quality: PhotoQuality.original), isA<PassPhoto>());
      // Keeping metadata but scaling: re-encode.
      expect(reencodes(plan(PhotoFormat.jpeg, strip: false), png: false, maxEdge: 2560), isTrue);
    });

    test('a PNG with transparency stays PNG, an opaque one becomes JPEG', () {
      expect(reencodes(plan(PhotoFormat.png, hasAlpha: true), png: true, maxEdge: 2560), isTrue);
      expect(reencodes(plan(PhotoFormat.webp, hasAlpha: true), png: true, maxEdge: 2560), isTrue);
      expect(reencodes(plan(PhotoFormat.png, hasAlpha: false), png: false, maxEdge: 2560), isTrue);
    });

    test('native photos keep today\'s path', () {
      expect(plan(PhotoFormat.jpeg, canConvert: false), isA<PassPhoto>());
      expect(plan(PhotoFormat.png, canConvert: false), isA<PassPhoto>());
    });
  });

  group('fitSize', () {
    test('scales the long edge to the limit and keeps the shape', () {
      expect(fitSize(4032, 3024, maxEdge: 2560), (2560, 1920));
      expect(fitSize(3024, 4032, maxEdge: 2560), (1920, 2560));
    });

    test('never scales up', () {
      expect(fitSize(1000, 500, maxEdge: 2560), (1000, 500));
      expect(fitSize(1000, 500), (1000, 500));
    });

    test('keeps the area under the cap for the original setting', () {
      final (w, h) = fitSize(8064, 6048, maxArea: originalMaxArea);
      expect(w * h <= originalMaxArea, isTrue);
      expect(w * h > originalMaxArea * 0.99, isTrue);
      expect((w / h - 8064 / 6048).abs() < 0.001, isTrue);
    });

    test('is at least one pixel', () {
      expect(fitSize(0, 0), (1, 1));
      expect(fitSize(1, 100000, maxEdge: 10), (1, 10));
    });
  });

  group('photo facts from the bytes', () {
    test('PNG transparency: colour type 4 or 6, or a tRNS chunk', () {
      expect(photoHasAlpha(_png(colourType: 6), PhotoFormat.png), isTrue);
      expect(photoHasAlpha(_png(colourType: 4), PhotoFormat.png), isTrue);
      expect(photoHasAlpha(_png(colourType: 2), PhotoFormat.png), isFalse);
      expect(photoHasAlpha(_png(colourType: 2, extraChunks: ['tRNS']), PhotoFormat.png), isTrue);
    });

    test('WebP transparency from the VP8X alpha flag', () {
      expect(photoHasAlpha(_webpVp8x(0x10), PhotoFormat.webp), isTrue);
      expect(photoHasAlpha(_webpVp8x(0x00), PhotoFormat.webp), isFalse);
    });

    test('animation: the WebP flag, and an acTL chunk before the image data for PNG', () {
      expect(photoIsAnimated(_webpVp8x(0x02), PhotoFormat.webp), isTrue);
      expect(photoIsAnimated(_webpVp8x(0x00), PhotoFormat.webp), isFalse);
      expect(photoIsAnimated(_png(extraChunks: ['acTL']), PhotoFormat.png), isTrue);
      expect(photoIsAnimated(_png(), PhotoFormat.png), isFalse);
    });

    test('the converted name takes the new extension', () {
      expect(convertedName('IMG_0042.HEIC', png: false), 'IMG_0042.jpg');
      expect(convertedName('scan', png: false), 'scan.jpg');
      expect(convertedName('shot.png', png: true), 'shot.png');
    });
  });

  group('preparePhoto', () {
    OutgoingFile heic([String name = 'photo.heic']) =>
        OutgoingFile(name: name, mime: 'image/heic', bytes: _ascii('definitely not an image'));

    test('a HEIC the browser cannot decode is refused, with no bytes returned', () async {
      final fake = _FakeEncoder(null);
      await expectLater(
        preparePhoto(heic(), strip: true, quality: PhotoQuality.standard, encoder: fake),
        throwsA(isA<PhotoRefused>().having((e) => e.reason, 'reason', PhotoRefuseReason.unsupportedFormat)),
      );
      expect(fake.calls, 1);
    });

    test('on the native apps a HEIC is refused without trying to convert it', () async {
      await expectLater(
        preparePhoto(heic(), strip: true, quality: PhotoQuality.standard, encoder: null),
        throwsA(isA<PhotoRefused>().having((e) => e.encoderMissing, 'encoderMissing', isTrue)),
      );
    });

    test('a decodable HEIC is sent as a JPEG named .jpg, with the size the browser measured', () async {
      final fake = _FakeEncoder(EncodedPhoto(bytes: _ascii('jpeg'), width: 2560, height: 1920));
      final out = await preparePhoto(heic(), strip: true, quality: PhotoQuality.standard, encoder: fake);
      expect(out.name, 'photo.jpg');
      expect(out.mime, 'image/jpeg');
      expect(out.width, 2560);
      expect(out.height, 1920);
      expect(fake.lastMaxEdge, 2560);
      expect(fake.lastPng, isFalse);
    });

    test('a damaged JPEG says so, rather than the format message', () async {
      final jpeg = OutgoingFile(name: 'a.jpg', mime: 'image/jpeg', bytes: _b([0xFF, 0xD8, 0xFF, 0, 0]));
      await expectLater(
        preparePhoto(jpeg, strip: true, quality: PhotoQuality.original, encoder: _FakeEncoder(null)),
        throwsA(isA<PhotoRefused>().having((e) => e.reason, 'reason', PhotoRefuseReason.damaged)),
      );
    });
  });
}

class _FakeEncoder implements PhotoEncoder {
  _FakeEncoder(this.result);
  final EncodedPhoto? result;
  int calls = 0;
  int? lastMaxEdge;
  bool? lastPng;

  @override
  Future<EncodedPhoto?> encode(Uint8List bytes, {required bool png, int? maxEdge, int? maxArea}) async {
    calls++;
    lastMaxEdge = maxEdge;
    lastPng = png;
    return result;
  }
}
