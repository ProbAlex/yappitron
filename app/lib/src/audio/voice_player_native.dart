// The native player: the `audioplayers` package, given the decrypted bytes directly.

import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart' as ap;

import 'voice_player.dart';

/// The player for the native apps.
class NativeVoicePlayer implements VoicePlayer {
  NativeVoicePlayer() {
    _subs
      ..add(_player.onPlayerStateChanged.listen((s) {
        switch (s) {
          case ap.PlayerState.playing:
            _set(PlayerState.playing);
          case ap.PlayerState.paused:
            _set(PlayerState.paused);
          case ap.PlayerState.completed:
            _set(PlayerState.ended);
          case ap.PlayerState.stopped:
            if (_state == PlayerState.playing || _state == PlayerState.paused) _set(PlayerState.ready);
          case ap.PlayerState.disposed:
            break;
        }
      }))
      ..add(_player.onPositionChanged.listen((p) {
        if (!_position.isClosed) _position.add(p);
      }))
      ..add(_player.onDurationChanged.listen((d) {
        if (d > Duration.zero) _duration = d;
      }));
  }

  final _player = ap.AudioPlayer();
  final _states = StreamController<PlayerState>.broadcast();
  final _position = StreamController<Duration>.broadcast();
  final _subs = <StreamSubscription<Object?>>[];
  PlayerState _state = PlayerState.idle;
  Duration _duration = Duration.zero;
  bool _disposed = false;

  @override
  PlayerState get state => _state;

  @override
  Stream<PlayerState> get states => _states.stream;

  @override
  Stream<Duration> get position => _position.stream;

  @override
  Duration get duration => _duration;

  void _set(PlayerState s) {
    if (_state == s) return;
    _state = s;
    if (!_states.isClosed) _states.add(s);
  }

  @override
  Future<void> load(List<int> bytes, String mime, {Duration? knownDuration}) async {
    _duration = knownDuration ?? Duration.zero;
    if (!VoicePlayer.canPlay(mime)) {
      _set(PlayerState.unsupported);
      return;
    }
    _set(PlayerState.loading);
    try {
      await _player.setReleaseMode(ap.ReleaseMode.stop);
      final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
      await _player.setSourceBytes(data, mimeType: mime);
      _set(PlayerState.ready);
    } catch (_) {
      _set(PlayerState.error);
    }
  }

  @override
  Future<void> play() async {
    if (_state == PlayerState.unsupported) return;
    try {
      if (_state == PlayerState.ended) {
        await _player.seek(Duration.zero);
      }
      await _player.resume();
    } catch (_) {
      _set(PlayerState.error);
    }
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration to) => _player.seek(to);

  @override
  Future<void> setRate(double rate) {
    checkPlaybackRate(rate);
    return _player.setPlaybackRate(rate);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final s in _subs) {
      await s.cancel();
    }
    await _player.dispose();
    await _states.close();
    await _position.close();
  }
}

/// The player for this platform.
VoicePlayer createVoicePlayer() => NativeVoicePlayer();
