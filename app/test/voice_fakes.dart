// Fake recorder and player for tests of the voice feature (no microphone, no audio output).

import 'dart:async';
import 'dart:typed_data';

import 'package:yappitron/src/audio/peaks.dart';
import 'package:yappitron/src/audio/voice_player.dart';
import 'package:yappitron/src/audio/voice_recorder.dart';

/// A recorder that "hears" the levels a test feeds it. [stop] returns a clip of [bytes] whose length
/// is the time fed in with [advance].
class FakeVoiceRecorder implements VoiceRecorder {
  FakeVoiceRecorder({this.mime = 'audio/mp4', this.bytes = const [1, 2, 3], this.denyPermission = false});

  final String mime;
  final List<int> bytes;
  final bool denyPermission;

  final _levels = StreamController<double>.broadcast();
  final _peaks = PeakCollector();
  Duration _elapsed = Duration.zero;
  bool running = false;
  bool paused = false;
  bool disposed = false;
  int startCalls = 0;
  int cancelCalls = 0;

  /// Feeds one level sample, as the platform recorder would ~20 times a second.
  void hear(double level) {
    _peaks.add(level);
    _levels.add(level);
  }

  /// Adds recorded time (it does not pass by itself).
  void advance(Duration by) => _elapsed += by;

  @override
  bool get canPause => true;

  @override
  Stream<double> get levels => _levels.stream;

  @override
  Duration get elapsed => _elapsed;

  @override
  Future<void> start() async {
    if (denyPermission) throw const VoiceError(VoiceErrorKind.permissionDenied);
    startCalls++;
    running = true;
  }

  @override
  Future<VoiceClip?> stop() async {
    if (!running) return null;
    running = false;
    if (bytes.isEmpty) return null;
    return VoiceClip(
      bytes: Uint8List.fromList(bytes),
      mime: mime,
      durationMs: _elapsed.inMilliseconds,
      peaks: _peaks.finish(),
    );
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
    running = false;
  }

  @override
  Future<void> pause() async => paused = true;

  @override
  Future<void> resume() async => paused = false;

  @override
  Future<void> dispose() async {
    running = false;
    disposed = true;
    await _levels.close();
  }
}

/// A player that holds the loaded bytes and moves its position when a test says so.
class FakeVoicePlayer implements VoicePlayer {
  final _states = StreamController<PlayerState>.broadcast();
  final _position = StreamController<Duration>.broadcast();
  PlayerState _state = PlayerState.idle;
  Duration _duration = Duration.zero;
  Duration _at = Duration.zero;
  double rate = 1;
  List<int>? loaded;
  String? loadedMime;
  bool disposed = false;

  @override
  PlayerState get state => _state;

  @override
  Stream<PlayerState> get states => _states.stream;

  @override
  Stream<Duration> get position => _position.stream;

  @override
  Duration get duration => _duration;

  void _set(PlayerState s) {
    _state = s;
    _states.add(s);
  }

  @override
  Future<void> load(List<int> bytes, String mime, {Duration? knownDuration}) async {
    loaded = bytes;
    loadedMime = mime;
    _duration = knownDuration ?? const Duration(seconds: 3);
    _set(VoicePlayer.canPlay(mime) ? PlayerState.ready : PlayerState.unsupported);
  }

  @override
  Future<void> play() async {
    if (_state == PlayerState.unsupported) return;
    _set(PlayerState.playing);
  }

  @override
  Future<void> pause() async {
    if (_state == PlayerState.playing) _set(PlayerState.paused);
  }

  @override
  Future<void> seek(Duration to) async {
    _at = to;
    _position.add(_at);
  }

  /// Moves the playhead as the platform would while playing.
  void tick(Duration to) {
    _at = to;
    _position.add(to);
    if (_at >= _duration) _set(PlayerState.ended);
  }

  @override
  Future<void> setRate(double r) async {
    checkPlaybackRate(r);
    rate = r;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _states.close();
    await _position.close();
  }
}
