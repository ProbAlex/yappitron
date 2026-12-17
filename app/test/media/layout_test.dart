import 'dart:ui' show Rect, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/ui/media/layout.dart';

void main() {
  group('media width follows the chat column', () {
    test('75% of the column, capped at 420 dp', () {
      expect(mediaMaxWidth(340), 255);
      expect(mediaMaxWidth(390), 292.5);
      expect(mediaMaxWidth(800), 420);
      expect(mediaMaxWidth(1200), 420);
    });
  });

  group('single image box', () {
    test('uses the stored aspect ratio before the bytes load', () {
      final box = singleImageBox(maxWidth: 300, width: 1600, height: 900);
      expect(box.width, 300);
      expect(box.height, closeTo(168.75, 0.01));
    });

    test('is never wider than the picture itself (no upscaling)', () {
      final box = singleImageBox(maxWidth: 420, width: 200, height: 100);
      expect(box, const Size(200, 100));
    });

    test('a tall picture stops at the height cap and the width gives way', () {
      final box = singleImageBox(maxWidth: 300, width: 1000, height: 4000);
      expect(box.height, kMaxMediaHeight);
      expect(box.width, closeTo(kMaxMediaHeight / 4, 0.01));
    });

    test('falls back to 4:3 when the size is unknown', () {
      final box = singleImageBox(maxWidth: 300);
      expect(box.width, 300);
      expect(box.height, closeTo(225, 0.01));
      expect(singleImageBox(maxWidth: 300, width: 0, height: 10).height, closeTo(225, 0.01));
    });

    test('several widths: phone, narrow chat pane, desktop', () {
      for (final col in [320.0, 360.0, 390.0, 700.0, 1280.0]) {
        final max = mediaMaxWidth(col);
        final box = singleImageBox(maxWidth: max, width: 3000, height: 2000);
        expect(box.width, max, reason: 'column $col');
        expect(box.height, closeTo(max / 1.5, 0.01), reason: 'column $col');
        expect(box.width, lessThanOrEqualTo(420));
      }
    });
  });

  group('grid tiles', () {
    const box = Size(300, 225);

    test('1 image fills the box', () {
      final t = gridTiles(1, box);
      expect(t, hasLength(1));
      expect(t.single.rect, const Rect.fromLTWH(0, 0, 300, 225));
    });

    test('2 images sit side by side', () {
      final t = gridTiles(2, box);
      expect(t.map((g) => g.index), [0, 1]);
      expect(t[0].rect.top, t[1].rect.top);
      expect(t[0].rect.right, lessThan(t[1].rect.left));
      expect(t[1].rect.right, closeTo(300, 0.001));
    });

    test('3 images: one large on the left, two small stacked on the right', () {
      final t = gridTiles(3, box);
      expect(t, hasLength(3));
      expect(t[0].rect.width, greaterThan(t[1].rect.width));
      expect(t[1].rect.left, t[2].rect.left);
      expect(t[2].rect.top, greaterThan(t[1].rect.bottom));
      expect(t[2].rect.bottom, closeTo(225, 0.001));
    });

    test('4 images: a 2x2 grid with no count', () {
      final t = gridTiles(4, box);
      expect(t, hasLength(4));
      expect(t.every((g) => g.overflow == 0), isTrue);
      expect(t.map((g) => g.rect.topLeft).toSet(), hasLength(4));
    });

    test('5 and 6 images show four tiles and the last carries "+N"', () {
      final five = gridTiles(5, box);
      expect(five, hasLength(4));
      expect(five.last.overflow, 1);
      final six = gridTiles(6, box);
      expect(six, hasLength(4));
      expect(six.last.overflow, 2);
      expect(six.take(3).every((g) => g.overflow == 0), isTrue);
    });

    test('every tile stays inside the box, for 1 to 6 images', () {
      for (var n = 1; n <= 6; n++) {
        final t = gridTiles(n, box);
        expect(t, isNotEmpty, reason: '$n images');
        for (final g in t) {
          expect(g.rect.left, greaterThanOrEqualTo(-0.001), reason: '$n images');
          expect(g.rect.top, greaterThanOrEqualTo(-0.001), reason: '$n images');
          expect(g.rect.right, lessThanOrEqualTo(300.001), reason: '$n images');
          expect(g.rect.bottom, lessThanOrEqualTo(225.001), reason: '$n images');
        }
      }
    });

    test('no images, no tiles', () {
      expect(gridTiles(0, box), isEmpty);
    });
  });

  group('middleEllipsize', () {
    bool Function(String) fitsIn(int n) =>
        (s) => s.length <= n;

    test('keeps the start and the end (the extension)', () {
      final out = middleEllipsize('a-very-long-file-name.pdf', fitsIn(12));
      expect(out.length, lessThanOrEqualTo(12));
      expect(out, startsWith('a-'));
      expect(out, endsWith('.pdf'));
      expect(out, contains('…'));
    });

    test('returns the name when it fits', () {
      expect(middleEllipsize('short.txt', fitsIn(20)), 'short.txt');
    });

    test('never returns something that does not fit (unless only the ellipsis is left)', () {
      expect(middleEllipsize('abcdef.zip', fitsIn(4)).length, lessThanOrEqualTo(4));
    });
  });
}
