import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../audio/voice_player.dart';
import '../../audio/voice_player_factory.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';

/// One player for the conversation, so notes never overlap and playback can continue when a row scrolls away.
class VoicePlayback extends ChangeNotifier {
  VoicePlayback(
    this.app,
    this.conversationId, {
    this.factory = createVoicePlayer,
  });
  final YapApp app;
  final String conversationId;
  final VoicePlayer Function() factory;

  VoicePlayer? _player;
  StreamSubscription<PlayerState>? _states;
  StreamSubscription<Duration>? _positions;
  Attachment? attachment;
  int? sequence;
  PlayerState state = PlayerState.idle;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  double rate = 1;
  bool downloadFailed = false;
  bool _disposed = false;
  int _generation = 0;

  bool active(ChatMessage message, Attachment voice) =>
      sequence == message.seq && attachment?.id == voice.id;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _clearPlayer() async {
    final player = _player;
    final states = _states;
    final positions = _positions;
    _player = null;
    _states = null;
    _positions = null;
    await states?.cancel();
    await positions?.cancel();
    try {
      await player?.dispose();
    } catch (_) {
      // A platform audio failure must not prevent the next note from loading.
    }
  }

  Future<void> play(
    ChatMessage message,
    Attachment voice, {
    double? seekTo,
  }) async {
    if (_disposed) return;
    if (active(message, voice) && state == PlayerState.loading) return;
    if (active(message, voice) &&
        _player != null &&
        state != PlayerState.error &&
        state != PlayerState.unsupported) {
      if (seekTo != null) await seek(seekTo);
      if (state == PlayerState.ended && seekTo == null) {
        await _player?.seek(Duration.zero);
      }
      await _player?.play();
      return;
    }
    final generation = ++_generation;
    sequence = message.seq;
    attachment = voice;
    position = Duration.zero;
    duration = Duration(milliseconds: voice.durationMs ?? 0);
    state = PlayerState.loading;
    downloadFailed = false;
    _changed();
    await _clearPlayer();
    if (_disposed || generation != _generation) return;
    try {
      final bytes = await app.loadVoice(voice);
      if (_disposed || generation != _generation) return;
      final player = factory();
      _player = player;
      _states = player.states.listen((next) {
        if (_disposed || generation != _generation) return;
        state = next;
        if (player.duration > Duration.zero) duration = player.duration;
        _changed();
        if (next == PlayerState.ended) unawaited(_advance(message, generation));
      });
      _positions = player.position.listen((at) {
        if (_disposed || generation != _generation) return;
        position = at;
        if (player.duration > Duration.zero) duration = player.duration;
        if (playedEnough(at, duration) &&
            !app.isPlayed(conversationId, message.seq)) {
          unawaited(app.markPlayed(conversationId, message.seq));
        }
        _changed();
      });
      await player.load(bytes, voice.mime, knownDuration: duration);
      if (_disposed || generation != _generation) return;
      state = player.state;
      if (state == PlayerState.unsupported || state == PlayerState.error) {
        _changed();
        return;
      }
      await player.setRate(rate);
      if (seekTo != null) await seek(seekTo);
      if (!_disposed && generation == _generation) await player.play();
    } catch (_) {
      if (_disposed || generation != _generation) return;
      downloadFailed = _player == null;
      state = PlayerState.error;
      _changed();
    }
  }

  Future<void> toggle(ChatMessage message, Attachment voice) async {
    if (active(message, voice)) {
      if (state == PlayerState.loading) return;
      if (state == PlayerState.playing) {
        await _player?.pause();
        return;
      }
    }
    await play(message, voice);
  }

  Future<void> seek(double fraction) async {
    final target = Duration(
      milliseconds: (duration.inMilliseconds * fraction.clamp(0.0, 1.0))
          .round(),
    );
    await _player?.seek(target);
  }

  Future<void> changeRate() async {
    rate =
        playbackRates[(playbackRates.indexOf(rate) + 1) % playbackRates.length];
    await _player?.setRate(rate);
    _changed();
  }

  Future<void> _advance(ChatMessage message, int generation) async {
    await app.markPlayed(conversationId, message.seq);
    if (_disposed || generation != _generation || state != PlayerState.ended) {
      return;
    }
    final next = app.nextUnplayedVoice(conversationId, message.seq);
    if (next != null) await play(next.message, next.voice);
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    unawaited(_clearPlayer());
    super.dispose();
  }
}

class VoicePlaybackScope extends InheritedWidget {
  const VoicePlaybackScope({
    super.key,
    required this.playback,
    required super.child,
  });

  final VoicePlayback playback;

  static VoicePlayback? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<VoicePlaybackScope>()
      ?.playback;

  @override
  bool updateShouldNotify(VoicePlaybackScope oldWidget) =>
      oldWidget.playback != playback;
}
