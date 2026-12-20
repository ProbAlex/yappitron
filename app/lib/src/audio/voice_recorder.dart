// Recording a voice message. This file is pure Dart: the interface, the clip, the typed error
// and the choice of recording format. The browser and native recorders implement [VoiceRecorder]
// (see voice_recorder_factory.dart).

import 'dart:typed_data';

import '../ui/strings/voice.dart';

/// A finished recording, ready to be sent as a voice message.
class VoiceClip {
  VoiceClip({required this.bytes, required this.mime, required this.durationMs, required this.peaks});

  /// The encoded audio (what the recorder produced, not decoded).
  final Uint8List bytes;

  /// The audio MIME type as the recorder reports it (`audio/mp4`, `audio/webm;codecs=opus`, ...).
  final String mime;
  final int durationMs;

  /// Exactly 64 peaks, each 0..255 (see peaks.dart).
  final List<int> peaks;
}

enum VoiceErrorKind { permissionDenied, noMicrophone, failed }

/// Something the person can be told about. [kind] decides the message; the message is plain text.
class VoiceError implements Exception {
  const VoiceError(this.kind);
  final VoiceErrorKind kind;

  String get message => switch (kind) {
        VoiceErrorKind.permissionDenied => VoiceStrings.permissionDenied,
        VoiceErrorKind.noMicrophone => VoiceStrings.noMicrophone,
        VoiceErrorKind.failed => VoiceStrings.recordFailed,
      };

  @override
  String toString() => 'VoiceError($kind)';
}

/// Records one voice message at a time. Call [start], then [stop] (which returns the clip) or
/// [cancel] (which discards it). Either one releases the microphone. [dispose] also releases it.
abstract class VoiceRecorder {
  /// Starts recording. Throws [VoiceError] when the microphone cannot be used.
  Future<void> start();

  /// Ends the recording and returns it, or null if nothing was recorded. When the five minute
  /// limit was reached first, the recorder has already stopped and this returns that clip.
  Future<VoiceClip?> stop();

  /// Ends the recording and throws it away.
  Future<void> cancel();

  /// Live input level, 0..1, about 20 values a second while recording.
  Stream<double> get levels;

  /// Recorded time so far. Paused time is not counted.
  Duration get elapsed;

  /// Whether this platform can pause a recording.
  bool get canPause;

  Future<void> pause();
  Future<void> resume();

  /// Releases the microphone and any other resource. Safe to call more than once.
  Future<void> dispose();
}

/// Recording formats the browser recorder may use, in order of preference (docs/V3_PLAN.md 4.2):
/// AAC in MP4 first (Safari, recent Chrome), then Opus in WebM or Ogg. [isSupported] is the
/// browser's `MediaRecorder.isTypeSupported`. Returns null when none is supported, which means
/// the browser picks its own default.
String? pickRecorderMime(bool Function(String) isSupported) {
  const preferred = [
    'audio/mp4;codecs=mp4a.40.2',
    'audio/mp4',
    'audio/webm;codecs=opus',
    'audio/ogg;codecs=opus',
  ];
  for (final m in preferred) {
    if (isSupported(m)) return m;
  }
  return null;
}

/// The MIME type to store for a recording. MP4 is stored as plain `audio/mp4` (the form the
/// protocol lists); WebM and Ogg keep their Opus codec parameter.
String voiceMimeFor(String recorded) {
  final base = recorded.split(';').first.trim().toLowerCase();
  if (base == 'audio/mp4' || base == 'audio/x-m4a' || base == 'audio/m4a' || base == 'audio/aac') {
    return 'audio/mp4';
  }
  if (base == 'audio/webm' || base == 'audio/ogg') return recorded.trim().toLowerCase();
  return recorded.trim().isEmpty ? 'audio/webm;codecs=opus' : recorded.trim().toLowerCase();
}

/// The file name a voice message gets, from its MIME type: `Voice message.m4a`, `.webm`, `.ogg`.
String voiceFileName(String mime) {
  final base = mime.split(';').first.trim().toLowerCase();
  final ext = switch (base) {
    'audio/mp4' => 'm4a',
    'audio/webm' => 'webm',
    'audio/ogg' => 'ogg',
    _ => 'audio',
  };
  return '${VoiceStrings.fileStem}.$ext';
}
