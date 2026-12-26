import 'package:flutter/foundation.dart' show kIsWeb;

import '../../state/call_session.dart';

// Copy for calls. Plain, human wording: no jargon and never a device id (see docs/CALLS.md).

/// The line a call leaves in the chat when it starts (a `sys` control message, shown to everyone).
String callStartedLine(String who) => '$who started a call';

/// The same line when the starter's name is not known.
const callStartedLineUnknown = 'Someone started a call';

abstract final class CallText {
  static const voiceCall = 'Start voice call';
  static const videoCall = 'Start video call';
  static const voiceCallTitle = 'Voice call';
  static const videoCallTitle = 'Video call';
  static const encrypted = 'End-to-end encrypted';
  static const encryptedDetail =
      'Only the people in this call can hear and see it.';
  static const reconnecting = 'Trying to reconnect';
  static const back = 'Back to chat';
  static const minimise = 'Minimise call';
  static const inCall = 'In a call';
  static const returnToCall = 'Return to call';
  static const leave = 'Leave call';
  static const waitingForOthers = 'Waiting for others to join';
  static const youLabel = 'You';
  static const someone = 'Someone';
  static const participant = 'Participant';
  static const cannotDecrypt = "Can't decrypt this person's video";
  static const connecting = 'Connecting...';
  static const retry = 'Try again';
  static const dismiss = 'OK';

  static const mute = 'Mute microphone';
  static const unmute = 'Unmute microphone';
  static const cameraOn = 'Turn camera on';
  static const cameraOff = 'Turn camera off';
  static const shareScreen = 'Share screen';
  static const stopSharing = 'Stop sharing';
  static const pickScreen = 'Choose what to share';
  static const cancel = 'Cancel';
  static const shareThis = 'Share';

  static const micOff = 'microphone off';
  static const micOn = 'microphone on';
  static const cameraOnState = 'camera on';
  static const sharing = 'sharing screen';
  static const speaking = 'speaking';
  static const screenTileLabel = "shared screen";

  static const incomingFrom = 'Incoming call from';
  static const accept = 'Accept';
  static const join = 'Join';
  static const joinCall = 'Join call';
  static const decline = 'Decline';
  static const videoAnswer = 'Join with video';

  static const errDisabled = 'Calls are not turned on for this server.';
  static const errMicrophone =
      "Yappitron can't use your microphone. Check the microphone permission in your settings.";
  static const errConnect =
      "Couldn't reach the call. Check your connection, then try again.";
  static const errConnectHint = 'Check your connection, then try again.';
  static const errRemoved =
      "You are no longer in this chat, so you can't follow the call any more.";
  static const errUnknown = 'Something went wrong with the call.';
  static const errAlreadyIn = 'You are already in a call. Leave it first.';
  static const errNotAccepted =
      'You can start a call once the chat is accepted.';
  static const errFailedTitle = "The call ended";
  static const errReach = "Couldn't reach the call";
  static const errMicDeniedTitle = "Microphone is blocked";
  static const errMicDenied = kIsWeb
      ? 'Allow the microphone for Yappitron in your browser or system settings, then try again.'
      : 'Allow the microphone for Yappitron in your device settings, then try again.';
  static const errCameraDeniedTitle = "Camera is blocked";
  static const errCameraDenied = kIsWeb
      ? 'Allow the camera for Yappitron in your browser or system settings, then try again.'
      : 'Allow the camera for Yappitron in your device settings, then try again.';
  static const errBrokenLink = 'This call link is damaged.';
  static const errNoScreen = 'There is no screen to share.';
  static const errCheckCall = "Couldn't check for an active call. Try again.";
  static const errCallEnded = 'This call has ended.';

  /// Android: the notification shown while the screen is shared (required by the system).
  static const androidShareTitle = 'Screen sharing';
  static const androidShareText = 'Yappitron is sharing your screen.';
}

/// What the call screen says for a failure (plain words, never a code).
String callFailureText(CallFailure failure) => switch (failure) {
  CallFailure.disabled => CallText.errDisabled,
  CallFailure.noMicrophone => CallText.errMicrophone,
  CallFailure.connect => CallText.errConnectHint,
  CallFailure.removed => CallText.errRemoved,
  CallFailure.none || CallFailure.unknown => CallText.errUnknown,
};
