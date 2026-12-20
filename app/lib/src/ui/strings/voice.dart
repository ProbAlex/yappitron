// Every user-visible string of voice messages. Plain and short.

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
  static const permissionDenied =
      'Yappitron cannot use the microphone. Allow it in your browser or system settings, then try again.';
  static const noMicrophone = 'No microphone was found on this device.';
  static const recordFailed = 'The recording could not be made. Try again.';
  static const cannotPlay = 'This device cannot play this recording.';
}
