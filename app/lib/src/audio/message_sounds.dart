import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

/// Short, local PCM tones. No file, network fetch or microphone access is involved.
Uint8List messageTone({required bool incoming}) {
  const sampleRate = 16000;
  const samples = 1440;
  final bytes = Uint8List(44 + samples * 2);
  final data = ByteData.sublistView(bytes);
  void ascii(int offset, String value) =>
      bytes.setRange(offset, offset + value.length, value.codeUnits);
  ascii(0, 'RIFF');
  data.setUint32(4, bytes.length - 8, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, samples * 2, Endian.little);
  final frequency = incoming ? 560.0 : 760.0;
  final sweep = incoming ? -80.0 : 100.0;
  for (var i = 0; i < samples; i++) {
    final progress = i / (samples - 1);
    final t = i / sampleRate;
    final envelope = math.pow(math.sin(math.pi * progress), 2);
    final wave = math.sin(
      2 * math.pi * (frequency * t + sweep * t * progress / 2),
    );
    data.setInt16(44 + i * 2, (wave * envelope * 4600).round(), Endian.little);
  }
  return bytes;
}

/// The setting is off by default. Audio feedback is best effort and never changes a send result.
class MessageSounds {
  AudioPlayer? _player;
  bool _disposed = false;
  bool _starting = false;
  int _generation = 0;
  DateTime? _last;
  late final _sent = messageTone(incoming: false);
  late final _received = messageTone(incoming: true);

  Future<void> play({required bool incoming}) async {
    final now = DateTime.now();
    if (_disposed ||
        _starting ||
        (_last != null &&
            now.difference(_last!) < const Duration(milliseconds: 180))) {
      return;
    }
    _last = now;
    _starting = true;
    final generation = _generation;
    try {
      final player = _player ??= AudioPlayer();
      await player.stop();
      if (!_disposed && generation == _generation) {
        await player.play(
          BytesSource(incoming ? _received : _sent, mimeType: 'audio/wav'),
        );
      }
    } catch (_) {
      // The platform may block autoplay or have no audio output.
    } finally {
      _starting = false;
    }
  }

  Future<void> stop() async {
    _generation++;
    try {
      await _player?.stop();
    } catch (_) {}
  }

  void dispose() {
    _disposed = true;
    final player = _player;
    _player = null;
    if (player != null) unawaited(player.dispose().catchError((Object _) {}));
  }
}
