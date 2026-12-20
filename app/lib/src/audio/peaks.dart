// Waveform peaks for a voice message: [voicePeakCount] values, each 0..255. Pure Dart, so the
// same maths runs in the browser, on the phone and in the tests.
//
// Levels are the recorder's samples (about 20 a second), each 0..1 where 1 is full scale. A peak is
// the largest level in its slice of the clip, so a short word still shows as a spike. Values are
// absolute, not stretched to the loudest moment, so a quiet recording looks quiet.

import 'dart:typed_data';

import 'voice_limits.dart';

/// Collects level samples while recording and gives the peaks at the end. Samples are stored as
/// bytes (0..255) so a five minute clip at 20 a second costs about 6 KB.
class PeakCollector {
  final _samples = BytesBuilder(copy: false);

  /// Number of samples added so far.
  int get length => _samples.length;

  /// Adds one level. Anything that is not a number is treated as silence; values outside 0..1
  /// are clamped.
  void add(double level) => _samples.addByte(levelToByte(level));

  /// The 64 peaks for everything added so far. Silence (or no samples) gives 64 zeros.
  List<int> finish() => peaksFromBytes(_samples.toBytes());

  /// Quantises one level sample to a byte, rounding half up. NaN counts as 0.
  static int levelToByte(double level) {
    if (level.isNaN || level <= 0) return 0;
    if (level >= 1) return 255;
    return (level * 255 + 0.5).floor();
  }
}

/// Exactly [voicePeakCount] peaks from a sequence of levels, each 0..1.
List<int> peaksFromLevels(Iterable<double> levels) =>
    peaksFromBytes(Uint8List.fromList([for (final l in levels) PeakCollector.levelToByte(l)]));

/// Exactly [count] peaks from level bytes (0..255).
///
/// Bucket `i` covers the samples from `i * n / count` up to (not including) `(i + 1) * n / count`.
/// When a clip has fewer samples than buckets, each bucket reads the one sample it lands on, so a
/// short clip still fills the strip. Each bucket takes the largest sample in its range.
List<int> peaksFromBytes(Uint8List samples, {int count = voicePeakCount}) {
  final n = samples.length;
  final out = List<int>.filled(count, 0);
  if (n == 0) return out;
  for (var i = 0; i < count; i++) {
    final start0 = (i * n) ~/ count;
    var start = start0;
    var end = ((i + 1) * n) ~/ count;
    if (end <= start) end = start + 1;
    if (start >= n) start = n - 1;
    if (end > n) end = n;
    var peak = 0;
    for (var j = start; j < end; j++) {
      if (samples[j] > peak) peak = samples[j];
    }
    out[i] = peak;
  }
  return out;
}
