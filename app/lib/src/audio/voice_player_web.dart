// The browser player: an <audio> element on a blob URL made from the decrypted bytes. The URL is
// revoked when the player is disposed. Only browser APIs (package:web, dart:js_interop) are used.

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'voice_player.dart';

/// The player for web browsers.
class WebVoicePlayer implements VoicePlayer {
  final _states = StreamController<PlayerState>.broadcast();
  final _position = StreamController<Duration>.broadcast();

  PlayerState _state = PlayerState.idle;
  Duration _duration = Duration.zero;
  Duration? _known;
  web.HTMLAudioElement? _el;
  String? _url;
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
    _unload();
    _known = knownDuration;
    _duration = knownDuration ?? Duration.zero;
    if (!VoicePlayer.canPlay(mime)) {
      _set(PlayerState.unsupported);
      return;
    }
    _set(PlayerState.loading);
    final el = web.HTMLAudioElement();
    // The browser answers "probably", "maybe" or "" for a type. Empty means it cannot play it.
    if (el.canPlayType(mime).isEmpty) {
      _set(PlayerState.unsupported);
      return;
    }
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final blob = web.Blob(
      [data.toJS].toJS,
      web.BlobPropertyBag(type: mime),
    );
    final url = web.URL.createObjectURL(blob);
    _url = url;
    _el = el;
    el.setAttribute('playsinline', '');
    el.preload = 'auto';
    el.src = url;
    el.addEventListener('loadedmetadata', ((web.Event _) {
      if (_el != el) return;
      _syncDuration();
    }).toJS);
    el.addEventListener('durationchange', ((web.Event _) {
      if (_el != el) return;
      _syncDuration();
    }).toJS);
    el.addEventListener('timeupdate', ((web.Event _) {
      if (_el != el) return;
      if (!_position.isClosed) _position.add(_seconds(el.currentTime));
    }).toJS);
    el.addEventListener('playing', ((web.Event _) {
      if (_el != el) return;
      _set(PlayerState.playing);
    }).toJS);
    el.addEventListener('pause', ((web.Event _) {
      if (_el != el) return;
      if (_state == PlayerState.playing) _set(PlayerState.paused);
    }).toJS);
    el.addEventListener('ended', ((web.Event _) {
      if (_el != el) return;
      _set(PlayerState.ended);
    }).toJS);
    el.addEventListener('error', ((web.Event _) {
      if (_el != el) return;
      _set(PlayerState.error);
    }).toJS);
    _set(PlayerState.ready);
  }

  /// Uses the element's length, or the length the message carries when the browser does not know
  /// it (a WebM from Chrome reports infinity).
  void _syncDuration() {
    final el = _el;
    if (el == null) return;
    final secs = el.duration;
    final fromEl = secs.isFinite && secs > 0 ? _seconds(secs) : null;
    _duration = fromEl ?? _known ?? Duration.zero;
  }

  static Duration _seconds(num s) => Duration(milliseconds: (s * 1000).round());

  @override
  Future<void> play() async {
    final el = _el;
    if (el == null || _state == PlayerState.unsupported) return;
    try {
      await el.play().toDart;
      _set(PlayerState.playing);
    } catch (_) {
      _set(PlayerState.error);
    }
  }

  @override
  Future<void> pause() async {
    _el?.pause();
    if (_state == PlayerState.playing) _set(PlayerState.paused);
  }

  @override
  Future<void> seek(Duration to) async {
    final el = _el;
    if (el == null) return;
    el.currentTime = to.inMilliseconds / 1000;
    if (!_position.isClosed) _position.add(to);
  }

  @override
  Future<void> setRate(double rate) async {
    checkPlaybackRate(rate);
    _el?.playbackRate = rate;
  }

  void _unload() {
    final el = _el;
    _el = null;
    if (el != null) {
      el.pause();
      el.removeAttribute('src');
    }
    final url = _url;
    _url = null;
    if (url != null) web.URL.revokeObjectURL(url);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _unload();
    await _states.close();
    await _position.close();
  }
}

/// The player for this platform.
VoicePlayer createVoicePlayer() => WebVoicePlayer();
