// The browser recorder: getUserMedia for the microphone, MediaRecorder for the audio, an
// AnalyserNode for the live level. Only browser APIs are used here (package:web and dart:js_interop),
// never a native plugin.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'peaks.dart';
import 'voice_limits.dart';
import 'voice_recorder.dart';

const _levelTick = Duration(milliseconds: 50);
const _fftSize = 2048;

/// The recorder for this platform.
VoiceRecorder createVoiceRecorder() => WebVoiceRecorder();

/// The recorder for web browsers (Safari on iPhone included).
class WebVoiceRecorder implements VoiceRecorder {
  final _levels = StreamController<double>.broadcast();
  final _peaks = PeakCollector();
  final _chunks = <web.Blob>[];
  final _elapsed = Stopwatch();

  web.MediaStream? _stream;
  web.MediaRecorder? _recorder;
  web.AudioContext? _audio;
  Timer? _tick;
  Timer? _limit;
  JSAny? _wakeLock;
  String? _chosenMime;
  Future<VoiceClip?>? _finishing;
  bool _cancelled = false;
  bool _disposed = false;

  @override
  bool get canPause => true;

  @override
  Stream<double> get levels => _levels.stream;

  @override
  Duration get elapsed => _elapsed.elapsed;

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

  @override
  Future<void> start() async {
    if (_recorder != null || _cancelled || _disposed) return;
    final web.MediaStream stream;
    try {
      final constraints = {
        'audio': {'echoCancellation': true, 'noiseSuppression': true},
      }.jsify() as web.MediaStreamConstraints;
      stream = await web.window.navigator.mediaDevices.getUserMedia(constraints).toDart;
    } catch (e) {
      throw VoiceError(_kindFor(_errorName(e)));
    }
    if (_cancelled || _disposed) {
      for (final track in stream.getTracks().toDart) {
        track.stop();
      }
      return;
    }
    _stream = stream;
    try {
      _chosenMime = pickRecorderMime((m) => web.MediaRecorder.isTypeSupported(m));
      final options = web.MediaRecorderOptions(audioBitsPerSecond: 32000);
      if (_chosenMime != null) options.mimeType = _chosenMime!;
      final recorder = web.MediaRecorder(stream, options);
      recorder.ondataavailable = (web.BlobEvent e) {
        if (e.data.size > 0) _chunks.add(e.data);
      }.toJS;
      _recorder = recorder;
      _startLevels(stream);
      recorder.start();
      _elapsed
        ..reset()
        ..start();
      _armLimitTimer();
      await _keepScreenAwake();
      if (_cancelled || _disposed) {
        await (_finishing ??= _finish());
        _release();
      }
    } catch (_) {
      _release();
      throw const VoiceError(VoiceErrorKind.failed);
    }
  }

  void _startLevels(web.MediaStream stream) {
    final ctx = web.AudioContext();
    _audio = ctx;
    final source = ctx.createMediaStreamSource(stream);
    final analyser = ctx.createAnalyser()..fftSize = _fftSize;
    source.connect(analyser); // not connected to the speakers: no echo
    final buf = Float32List(_fftSize);
    _tick = Timer.periodic(_levelTick, (_) {
      analyser.getFloatTimeDomainData(buf.toJS);
      var sum = 0.0;
      for (final x in buf) {
        sum += x * x;
      }
      final rms = math.sqrt(sum / buf.length);
      // dBFS mapped to 0..1 over a 60 dB range.
      final db = 20 * math.log(rms) / math.ln10;
      final level = ((db + 60) / 60).clamp(0.0, 1.0).toDouble();
      if (_recorder?.state == 'recording') _peaks.add(level);
      if (!_levels.isClosed) _levels.add(level);
    });
  }

  @override
  Future<VoiceClip?> stop() => _finishing ??= _finish();

  Future<VoiceClip?> _finish() async {
    final recorder = _recorder;
    if (recorder == null) return null;
    final elapsedMs = _elapsed.elapsedMilliseconds;
    _elapsed.stop();
    _limit?.cancel();
    _limit = null;
    final stopped = Completer<void>();
    if (recorder.state != 'inactive') {
      recorder.onstop = (web.Event _) {
        if (!stopped.isCompleted) stopped.complete();
      }.toJS;
      recorder.stop();
      await stopped.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    }
    final peaks = _peaks.finish();
    final mime = _mimeOf(recorder);
    final bytes = _cancelled || _chunks.isEmpty ? null : await _bytesOf(mime);
    _release();
    if (bytes == null || bytes.isEmpty) return null;
    return VoiceClip(
      bytes: bytes,
      mime: mime,
      durationMs: elapsedMs > maxVoiceMs ? maxVoiceMs : elapsedMs,
      peaks: peaks,
    );
  }

  String _mimeOf(web.MediaRecorder recorder) {
    final reported = recorder.mimeType;
    return voiceMimeFor(reported.isNotEmpty ? reported : (_chosenMime ?? 'audio/webm;codecs=opus'));
  }

  Future<Uint8List?> _bytesOf(String mime) async {
    final blob = web.Blob(_chunks.toJS, web.BlobPropertyBag(type: mime));
    final buffer = await blob.arrayBuffer().toDart;
    return buffer.toDart.asUint8List();
  }

  @override
  Future<void> cancel() async {
    _cancelled = true;
    await (_finishing ??= _finish());
    _release();
  }

  @override
  Future<void> pause() async {
    final recorder = _recorder;
    if (recorder == null || recorder.state != 'recording') return;
    recorder.pause();
    _elapsed.stop();
    _limit?.cancel();
    _limit = null;
  }

  @override
  Future<void> resume() async {
    final recorder = _recorder;
    if (recorder == null || recorder.state != 'paused') return;
    recorder.resume();
    _elapsed.start();
    _armLimitTimer();
  }

  Future<void> _keepScreenAwake() async {
    // iOS suspends a tab that sleeps mid-recording. Ignore every failure (no API, or refused).
    try {
      final nav = web.window.navigator as JSObject;
      if (!nav.has('wakeLock')) return;
      final lock = nav['wakeLock'] as JSObject;
      final acquired = await (lock.callMethod<JSPromise<JSAny?>>('request'.toJS, 'screen'.toJS)).toDart;
      if (_cancelled || _disposed) {
        try {
          if (acquired != null) (acquired as JSObject).callMethod<JSAny?>('release'.toJS);
        } catch (_) {}
        return;
      }
      _wakeLock = acquired;
    } catch (_) {
      _wakeLock = null;
    }
  }

  void _releaseScreen() {
    final lock = _wakeLock;
    _wakeLock = null;
    if (lock == null) return;
    try {
      (lock as JSObject).callMethod<JSAny?>('release'.toJS);
    } catch (_) {}
  }

  /// Stops every track (which releases the microphone) and the analyser.
  void _release() {
    _limit?.cancel();
    _limit = null;
    _tick?.cancel();
    _tick = null;
    _releaseScreen();
    final stream = _stream;
    _stream = null;
    if (stream != null) {
      for (final track in stream.getTracks().toDart) {
        track.stop();
      }
    }
    final audio = _audio;
    _audio = null;
    if (audio != null) {
      audio.close();
    }
    _recorder = null;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_recorder != null) {
      _cancelled = true;
      await (_finishing ??= _finish());
    }
    _release();
    await _levels.close();
  }
}

/// The name of a DOMException (or similar) thrown by the browser, or null.
String? _errorName(Object e) {
  try {
    final name = (e as JSObject)['name'];
    return name.isA<JSString>() ? (name as JSString).toDart : null;
  } catch (_) {
    return null;
  }
}

VoiceErrorKind _kindFor(String? name) => switch (name) {
      'NotAllowedError' || 'SecurityError' => VoiceErrorKind.permissionDenied,
      'NotFoundError' || 'OverconstrainedError' => VoiceErrorKind.noMicrophone,
      _ => VoiceErrorKind.failed,
    };
