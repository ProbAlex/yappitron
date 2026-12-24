import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/audio/message_sounds.dart';

void main() {
  test('the two local sounds are distinct, short, valid PCM WAV tones', () {
    final sent = messageTone(incoming: false);
    final received = messageTone(incoming: true);
    for (final tone in [sent, received]) {
      final data = ByteData.sublistView(tone);
      expect(String.fromCharCodes(tone.take(4)), 'RIFF');
      expect(String.fromCharCodes(tone.skip(8).take(4)), 'WAVE');
      expect(data.getUint32(4, Endian.little), tone.length - 8);
      expect(data.getUint32(40, Endian.little), tone.length - 44);
      expect(data.getUint32(24, Endian.little), 16000);
      expect(data.getInt16(44, Endian.little), 0);
      expect(data.getInt16(tone.length - 2, Endian.little), 0);
    }
    expect(sent, isNot(received));
  });
}
