// Playing a voice message. Pure Dart: the interface, the player states and the rules that do not
// depend on the platform. The browser and native players implement [VoicePlayer]
// (see voice_player_factory.dart).

/// The playback state the UI shows.
enum PlayerState {
  /// Nothing loaded yet.
  idle,

  /// Bytes are loaded but the platform is still reading them.
  loading,
  ready,
  playing,
  paused,
  ended,

  /// This device cannot decode the recording. The UI offers Save instead of Play.
  unsupported,
  error,
}

/// Playback rates the chip cycles through.
const playbackRates = [1.0, 1.5, 2.0];

/// A voice message counts as played once the position passes this share of its length.
const playedShare = 0.9;

/// Whether a position counts as having played the message: at or past [playedShare] of [total].
/// A zero or unknown length never counts.
bool playedEnough(Duration position, Duration total) {
  if (total <= Duration.zero) return false;
  return position.inMicroseconds >= total.inMicroseconds * playedShare;
}

abstract class VoicePlayer {
  /// Whether a recording of this MIME type is worth trying on this platform, judged from the type
  /// alone (AAC in MP4, Opus in WebM or Ogg, MP3, WAV). The browser player also asks the browser
  /// once [load] runs, and reports [PlayerState.unsupported] when it says no.
  static bool canPlay(String mime) {
    final base = mime.split(';').first.trim().toLowerCase();
    return const {
      'audio/mp4',
      'audio/aac',
      'audio/m4a',
      'audio/x-m4a',
      'audio/webm',
      'audio/ogg',
      'audio/mpeg',
      'audio/wav',
    }.contains(base);
  }

  /// Stream of states, for the UI to listen to.
  Stream<PlayerState> get states;

  /// Playback position while playing.
  Stream<Duration> get position;

  /// Length of the recording. Zero until known.
  Duration get duration;

  PlayerState get state;

  /// Loads the bytes. [knownDuration] is the length the message carries (`du`). A WebM written by
  /// Chrome has no length in its header, so the browser reports infinity; the player then uses this.
  Future<void> load(List<int> bytes, String mime, {Duration? knownDuration});

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);

  /// Sets the speed. Only 1, 1.5 and 2 are allowed.
  Future<void> setRate(double rate);

  /// Frees the player. Safe to call more than once.
  Future<void> dispose();
}

/// Checks a rate against [playbackRates].
void checkPlaybackRate(double rate) {
  if (!playbackRates.contains(rate)) {
    throw ArgumentError.value(rate, 'rate', 'must be one of $playbackRates');
  }
}
