import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';

import 'sound_source.dart';

/// Short, local PCM tones. No file, network fetch or microphone access is involved.
Uint8List messageTone({required bool incoming}) {
  const sampleRate = 16000;
  const samples = 1440;
  final bytes = Uint8List(44 + samples * 2);
  final data = ByteData.sublistView(bytes);
  _writeWavHeader(bytes, data, sampleRate: sampleRate, samples: samples);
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

/// Local looping PCM WAV ringtone for foreground incoming calls (two warm chimes followed by a
/// calm pause; zero network access).
Uint8List callRingtone() {
  const sampleRate = 16000;
  // 2.2 seconds total: chime 1 (0.00..0.32s), chime 2 (0.38..0.78s), silence (0.78..2.20s).
  const samples = 35200;
  final bytes = Uint8List(44 + samples * 2);
  final data = ByteData.sublistView(bytes);
  _writeWavHeader(bytes, data, sampleRate: sampleRate, samples: samples);

  void chime(int start, int length, double f1, double f2) {
    for (var i = 0; i < length; i++) {
      final p = i / (length - 1);
      final t = i / sampleRate;
      final env = math.sin(math.pi * p) * math.exp(-2.2 * p);
      final wave = 0.65 * math.sin(2 * math.pi * f1 * t) + 0.35 * math.sin(2 * math.pi * f2 * t);
      data.setInt16(44 + (start + i) * 2, (wave * env * 6200).round(), Endian.little);
    }
  }

  chime(0, 5120, 523.25, 659.25); // C5 + E5
  chime(6080, 6400, 659.25, 783.99); // E5 + G5
  return bytes;
}

void _writeWavHeader(Uint8List bytes, ByteData data, {required int sampleRate, required int samples}) {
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
}

/// The setting is off by default. Audio feedback is best effort and never changes a send result.
class MessageSounds {
  AudioPlayer? _player;
  AudioPlayer? _ringPlayer;
  bool _disposed = false;
  bool _starting = false;
  bool _ringing = false;
  int _generation = 0;
  int _ringGeneration = 0;
  DateTime? _last;
  ManagedSoundSource? _sentSource;
  ManagedSoundSource? _receivedSource;
  ManagedSoundSource? _ringSource;

  bool get isRinging => _ringing;

  static final AudioContext _ambientAudioContext = AudioContext(
    // On iOS, `.ambient` mixes with other audio automatically (and audioplayers asserts against
    // passing `mixWithOthers` explicitly with `.ambient`), so tones never clobber CallKit/WebRTC's
    // `.playAndRecord` audio session.
    iOS: AudioContextIOS(category: AVAudioSessionCategory.ambient),
  );

  Future<AudioPlayer> _ensurePlayer({required bool ring}) async {
    final existing = ring ? _ringPlayer : _player;
    if (existing != null) return existing;
    final player = AudioPlayer();
    if (ring) {
      _ringPlayer = player;
    } else {
      _player = player;
    }
    try {
      await player.setAudioContext(_ambientAudioContext);
    } catch (_) {
      // Best effort: tests or platforms without audio session configuration.
    }
    return player;
  }

  static bool _hasServicesBinding() {
    try {
      ServicesBinding.instance;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> play({required bool incoming}) async {
    final now = DateTime.now();
    if (_disposed ||
        _starting ||
        !_hasServicesBinding() ||
        (_last != null &&
            now.difference(_last!) < const Duration(milliseconds: 180))) {
      return;
    }
    _last = now;
    _starting = true;
    final generation = _generation;
    try {
      final player = await _ensurePlayer(ring: false);
      if (_disposed || generation != _generation) return;
      await player.stop();
      if (!_disposed && generation == _generation) {
        final managed = incoming
            ? (_receivedSource ??= ManagedSoundSource(messageTone(incoming: true)))
            : (_sentSource ??= ManagedSoundSource(messageTone(incoming: false)));
        await player.play(managed.source);
      }
    } catch (_) {
      // The platform may block autoplay or have no audio output.
    } finally {
      _starting = false;
    }
  }

  /// Starts playing the local looping ringtone for a foreground incoming call. Best effort.
  Future<void> startRingtone() async {
    if (_disposed || _ringing) return;
    _ringing = true;
    if (!_hasServicesBinding()) return;
    final gen = ++_ringGeneration;
    try {
      final player = await _ensurePlayer(ring: true);
      if (_disposed || !_ringing || gen != _ringGeneration) return;
      await player.setReleaseMode(ReleaseMode.loop);
      if (_disposed || !_ringing || gen != _ringGeneration) return;
      final managed = _ringSource ??= ManagedSoundSource(callRingtone());
      await player.play(managed.source);
    } catch (_) {
      // Best effort: tests or headless/autoplay-blocked environments have no audio output.
    }
  }

  /// Stops the incoming-call ringtone immediately.
  Future<void> stopRingtone() async {
    if (!_ringing && _ringPlayer == null) return;
    _ringing = false;
    _ringGeneration++;
    try {
      await _ringPlayer?.stop();
    } catch (_) {}
  }

  Future<void> stop() async {
    _generation++;
    await stopRingtone();
    try {
      await _player?.stop();
    } catch (_) {}
  }

  void dispose() {
    _disposed = true;
    _ringing = false;
    _ringGeneration++;
    final player = _player;
    _player = null;
    if (player != null) unawaited(player.dispose().catchError((Object _) {}));
    final ring = _ringPlayer;
    _ringPlayer = null;
    if (ring != null) unawaited(ring.dispose().catchError((Object _) {}));
    _sentSource?.dispose();
    _sentSource = null;
    _receivedSource?.dispose();
    _receivedSource = null;
    _ringSource?.dispose();
    _ringSource = null;
  }
}
