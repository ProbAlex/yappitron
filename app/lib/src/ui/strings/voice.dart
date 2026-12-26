// Every user-visible string of voice messages. Plain and short.

import 'package:flutter/foundation.dart' show kIsWeb;

abstract final class VoiceStrings {
  /// The chat list and notifications show this for a voice message.
  static const summary = 'Voice message';

  /// The name the audio file gets when it is saved or shared.
  static const fileStem = 'Voice message';

  static const tooShort =
      'That recording is too short. Hold the button a little longer.';
  static const tooLong = 'Voice messages can be up to 5 minutes long.';
  static const tooBig =
      'That recording is too large to send (the limit is 8 MB).';
  static const permissionDenied = kIsWeb
      ? 'Yappitron cannot use the microphone. Allow it in your browser or system settings, then try again.'
      : 'Yappitron cannot use the microphone. Allow it in your device settings, then try again.';
  static const noMicrophone = 'No microphone was found on this device.';
  static const recordFailed = 'The recording could not be made. Try again.';
  static const record = 'Record voice message';
  static const starting = 'Starting microphone…';
  static const finishing = 'Finishing recording…';
  static const sending = 'Sending voice message…';
  static const slideHelp = 'Slide left to cancel · slide up to lock';
  static const releaseToCancel = 'Release to cancel';
  static const discard = 'Discard recording';
  static const resume = 'Resume recording';
  static const pauseRecording = 'Pause recording';
  static const stop = 'Stop recording';
  static const listenBack = 'Listen back';
  static const send = 'Send voice message';
  static const play = 'Play voice message';
  static const pause = 'Pause voice message';
  static const retry = 'Retry download';
  static const download = 'Download voice message';
  static const downloadFailed = 'Could not download this voice message.';
  static const sendFailed = 'Could not send the voice message. Try again.';
  static const unplayed = 'Unplayed';
  static const scrub = 'Playback position';
  static String elapsed(String time) => 'Recording time $time';
  static String speed(double rate) => '${rate == 1 ? "1" : rate == 2 ? "2" : "1.5"}×';
  static const cannotPlay = 'This device cannot play this recording.';
}
