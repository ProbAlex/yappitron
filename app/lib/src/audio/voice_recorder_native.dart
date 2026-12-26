// The native recorder (Android, iOS, macOS, Windows, Linux): the `record` package, AAC in an m4a
// file, mono, 32 kbps, 44.1 kHz. The file is read into memory and deleted straight after.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'peaks.dart';
import 'voice_limits.dart';
import 'voice_recorder.dart';
import 'wakelock_guard.dart';

const _levelTick = Duration(milliseconds: 50);

/// The recorder for this platform.
VoiceRecorder createVoiceRecorder() => NativeVoiceRecorder();

/// The recorder for the native apps.
class NativeVoiceRecorder implements VoiceRecorder {
  final _levels = StreamController<double>.broadcast();
  final _peaks = PeakCollector();
  final _elapsed = Stopwatch();
  final _rec = AudioRecorder();

  StreamSubscription<Amplitude>? _amplitude;
  Timer? _limit;
  String? _path;
  bool _recording = false;
  bool _paused = false;
  Future<VoiceClip?>? _finishing;
  bool _cancelled = false;
  bool _disposed = false;
  bool _wakelockHeld = false;

  @override
  bool get canPause => true;

  @override
  Stream<double> get levels => _levels.stream;

  @override
  Duration get elapsed => _elapsed.elapsed;

  Future<void> _setWakelock(bool enable) async {
    if (enable == _wakelockHeld) return;
    _wakelockHeld = enable;
    if (enable) {
      await WakelockGuard.acquire();
    } else {
      await WakelockGuard.release();
    }
  }

  void _armLimitTimer() {
    _limit?.cancel();
    final leftMs = maxVoiceMs - _elapsed.elapsedMilliseconds;
    if (leftMs <= 0) {
      _finishing ??= _finish();
      return;
    }
    _limit = Timer(Duration(milliseconds: leftMs), () {
      _finishing ??= _finish();
    });
  }

  Future<void> _cleanupAbortedRecording(String path) async {
    try {
      await _rec.stop();
    } catch (_) {}
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
    await _setWakelock(false);
  }

  @override
  Future<void> start() async {
    if (_recording || _cancelled || _disposed) return;
    if (!await _rec.hasPermission()) throw const VoiceError(VoiceErrorKind.permissionDenied);
    if (_cancelled || _disposed) return;
    final dir = await getTemporaryDirectory();
    if (_cancelled || _disposed) return;
    final path = '${dir.path}/voice-${DateTime.now().microsecondsSinceEpoch}.m4a';
    try {
      await _rec.start(
        const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 32000, sampleRate: 44100, numChannels: 1),
        path: path,
      );
    } catch (_) {
      throw const VoiceError(VoiceErrorKind.failed);
    }
    if (_cancelled || _disposed) {
      await _cleanupAbortedRecording(path);
      return;
    }
    _path = path;
    _recording = true;
    _paused = false;
    _elapsed
      ..reset()
      ..start();
    _amplitude = _rec.onAmplitudeChanged(_levelTick).listen((a) {
      // dBFS (about -160 to 0) mapped to 0..1 over a 60 dB range.
      final level = ((a.current + 60) / 60).clamp(0.0, 1.0).toDouble();
      if (!_paused) _peaks.add(level);
      if (!_levels.isClosed) _levels.add(level);
    });
    _armLimitTimer();
    await _setWakelock(true);
    if (_cancelled || _disposed) {
      await (_finishing ??= _finish());
    }
  }

  @override
  Future<VoiceClip?> stop() => _finishing ??= _finish();

  Future<VoiceClip?> _finish() async {
    if (!_recording) {
      await _setWakelock(false);
      return null;
    }
    final elapsedMs = _elapsed.elapsedMilliseconds;
    _elapsed.stop();
    _recording = false;
    _limit?.cancel();
    _limit = null;
    String? path;
    try {
      path = await _rec.stop();
    } catch (_) {
      path = _path;
    }
    await _amplitude?.cancel();
    _amplitude = null;
    await _setWakelock(false);
    final peaks = _peaks.finish();
    final file = File(path ?? _path ?? '');
    Uint8List? bytes;
    try {
      if (!_cancelled && await file.exists()) bytes = await file.readAsBytes();
    } catch (_) {
      bytes = null;
    } finally {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    if (bytes == null || bytes.isEmpty) return null;
    return VoiceClip(
      bytes: bytes,
      mime: 'audio/mp4',
      durationMs: math.min(elapsedMs, maxVoiceMs),
      peaks: peaks,
    );
  }

  @override
  Future<void> cancel() async {
    _cancelled = true;
    await (_finishing ??= _finish());
  }

  @override
  Future<void> pause() async {
    if (!_recording || _paused) return;
    await _rec.pause();
    _paused = true;
    _elapsed.stop();
    _limit?.cancel();
    _limit = null;
  }

  @override
  Future<void> resume() async {
    if (!_recording || !_paused) return;
    await _rec.resume();
    _paused = false;
    _elapsed.start();
    _armLimitTimer();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_recording) {
      _cancelled = true;
      await (_finishing ??= _finish());
    }
    _limit?.cancel();
    _limit = null;
    await _amplitude?.cancel();
    await _setWakelock(false);
    await _rec.dispose();
    await _levels.close();
  }
}
