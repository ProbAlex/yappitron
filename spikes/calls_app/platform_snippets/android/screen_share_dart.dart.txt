// Android screen share: call ORDER matters. Source: livekit_client 2.15.0 example/lib/widgets/controls.dart
// (the example is Apache-2.0; this is a trimmed copy of its Android branch).
// Add to pubspec.yaml (NOT resolved or built here; versions from the example pubspec, unverified):
//   flutter_background: ^1.1.0
//   permission_handler: ^11.3.1   (only for bluetooth headset routing)
import 'package:flutter_background/flutter_background.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show Helper;
import 'package:livekit_client/livekit_client.dart';

Future<bool> startAndroidScreenShare(LocalParticipant participant) async {
  // 1. The user must grant the MediaProjection consent first. No consent, no share.
  final hasCapturePermission = await Helper.requestCapturePermission();
  if (!hasCapturePermission) return false;

  // 2. Start the mediaProjection foreground service (notification is mandatory on Android 14+).
  const androidConfig = FlutterBackgroundAndroidConfig(
    notificationTitle: 'Screen sharing',
    notificationText: 'Yappitron is sharing your screen.', // real copy goes in strings.dart
    notificationImportance: AndroidNotificationImportance.normal,
    notificationIcon: AndroidResource(name: 'ic_launcher', defType: 'mipmap'),
  );
  final ok = await FlutterBackground.initialize(androidConfig: androidConfig);
  if (!ok) return false;
  if (!FlutterBackground.isBackgroundExecutionEnabled) {
    await FlutterBackground.enableBackgroundExecution();
  }

  // 3. Only now publish the screen track.
  await participant.setScreenShareEnabled(true, captureScreenAudio: false);
  return true;
}

Future<void> stopAndroidScreenShare(LocalParticipant participant) async {
  await participant.setScreenShareEnabled(false);
  if (FlutterBackground.isBackgroundExecutionEnabled) {
    await FlutterBackground.disableBackgroundExecution();
  }
}
