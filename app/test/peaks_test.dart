// Peaks maths for voice messages: pure Dart, no core, no platform.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/audio/peaks.dart';

void main() {
  group('levelToByte', () {
    test('maps 0..1 to 0..255 with half-up rounding', () {
      expect(PeakCollector.levelToByte(0), 0);
      expect(PeakCollector.levelToByte(1), 255);
      expect(PeakCollector.levelToByte(0.5), 128); // 127.5 rounds up
      expect(PeakCollector.levelToByte(1 / 255), 1);
      expect(PeakCollector.levelToByte(0.001), 0); // 0.255 rounds down
    });

    test('clamps out-of-range values and treats NaN as silence', () {
      expect(PeakCollector.levelToByte(-3), 0);
      expect(PeakCollector.levelToByte(7), 255);
      expect(PeakCollector.levelToByte(double.nan), 0);
      expect(PeakCollector.levelToByte(double.infinity), 255);
    });
  });

  group('peaksFromLevels', () {
    test('always gives exactly 64 values', () {
      for (final n in [0, 1, 3, 63, 64, 65, 127, 128, 1000, 6000]) {
        expect(peaksFromLevels(List.filled(n, 0.5)), hasLength(64), reason: 'n=$n');
      }
    });

    test('silence gives 64 zeros, and so does no input', () {
      expect(peaksFromLevels(const []), List.filled(64, 0));
      expect(peaksFromLevels(List.filled(500, 0.0)), List.filled(64, 0));
    });

    test('a very short clip (one sample) fills every bucket with that sample', () {
      expect(peaksFromLevels(const [0.5]), List.filled(64, 128));
    });

    test('a short clip (three samples) shows the loud sample and nothing else', () {
      final peaks = peaksFromLevels(const [0.0, 1.0, 0.0]);
      expect(peaks, hasLength(64));
      expect(peaks.first, 0); // bucket 0 reads sample 0
      expect(peaks.last, 0); // bucket 63 reads sample 2
      expect(peaks.contains(255), isTrue);
      expect(peaks.toSet(), {0, 255});
    });

    test('a long clip (five minutes at 20 a second) takes the largest level in each slice', () {
      final levels = List<double>.filled(6000, 0.1);
      final slice10Start = 6000 * 10 ~/ 64; // 937
      levels[slice10Start + 5] = 0.9;
      final peaks = peaksFromLevels(levels);
      expect(peaks[10], 230); // 0.9 * 255 = 229.5, rounded up
      expect(peaks[9], 26); // 0.1 * 255 = 25.5, rounded up
      expect(peaks.where((p) => p == 230), hasLength(1));
    });

    test('each bucket is the max of its own range, not of its neighbours', () {
      final bytes = Uint8List(128); // two samples per bucket
      bytes[4] = 200; // bucket 2 (samples 4 and 5)
      bytes[127] = 90; // bucket 63 (samples 126 and 127)
      final peaks = peaksFromBytes(bytes);
      expect(peaks[2], 200);
      expect(peaks[1], 0);
      expect(peaks[3], 0);
      expect(peaks[63], 90);
    });

    test('values stay within 0..255', () {
      final levels = [for (var i = 0; i < 300; i++) (i % 17) / 16.0];
      final peaks = peaksFromLevels(levels);
      expect(peaks.every((p) => p >= 0 && p <= 255), isTrue);
      expect(peaks.reduce((a, b) => a > b ? a : b), 255);
    });
  });

  group('PeakCollector', () {
    test('collects samples one at a time and finishes like peaksFromLevels', () {
      final c = PeakCollector();
      final levels = [for (var i = 0; i < 1234; i++) ((i * 37) % 100) / 100];
      for (final l in levels) {
        c.add(l);
      }
      expect(c.length, 1234);
      expect(c.finish(), peaksFromLevels(levels));
    });

    test('an empty collector gives 64 zeros', () {
      expect(PeakCollector().finish(), List.filled(64, 0));
    });
  });
}
