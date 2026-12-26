// Firebase Cloud Messaging for the iOS and Android apps. Loaded lazily by push_registrar_io.dart.
// Foreground messages are ignored on purpose: the app is open, so the chat shows the message.

import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'push_base.dart';

const _iosBundleId = 'tech.leafyserver.yappitron';

/// Top-level background handler required by firebase_messaging when messages arrive while the
/// app is backgrounded or terminated. Nothing about a message is stored or logged here.
@pragma('vm:entry-point')
Future<void> _yapFcmBackgroundHandler(RemoteMessage message) async {}

/// Starts Firebase with the build's values (no config files) and returns the port.
Future<FcmPort> startFcm({
  required String apiKey,
  required String appId,
  required String senderId,
  required String projectId,
}) async {
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(
      options: FirebaseOptions(
        apiKey: apiKey,
        appId: appId,
        messagingSenderId: senderId,
        projectId: projectId,
        iosBundleId: Platform.isIOS ? _iosBundleId : null,
      ),
    );
  }
  FirebaseMessaging.onBackgroundMessage(_yapFcmBackgroundHandler);
  return FcmBridge._();
}

class FcmBridge implements FcmPort {
  FcmBridge._();

  FirebaseMessaging get _messaging => FirebaseMessaging.instance;

  /// Chat ids from notification taps: a tap while the app runs, or the one that started it.
  @override
  Stream<String> get openedChats async* {
    final first = await _messaging.getInitialMessage();
    final initial = first?.data['c'];
    if (initial is String && initial.isNotEmpty) yield initial;
    await for (final message in FirebaseMessaging.onMessageOpenedApp) {
      final c = message.data['c'];
      if (c is String && c.isNotEmpty) yield c;
    }
  }

  // onTokenRefresh and getToken are deprecated in favour of register()/onRegistered, but those
  // give a Firebase installation id for direct sends. The server needs the FCM token, so these stay.
  @override
  // ignore: deprecated_member_use
  Stream<String> get tokenRefresh => _messaging.onTokenRefresh;

  @override
  Future<PushPermission> permissionState() async {
    final s = (await _messaging.getNotificationSettings()).authorizationStatus;
    return switch (s) {
      AuthorizationStatus.authorized || AuthorizationStatus.provisional => PushPermission.granted,
      AuthorizationStatus.denied => PushPermission.denied,
      _ => PushPermission.prompt,
    };
  }

  /// On iOS, APNs delivers the device token asynchronously after permission is granted. Poll
  /// briefly with backoff (up to ~6 seconds) so first-time opt-in does not fail with
  /// `apns-token-not-set`.
  Future<String?> _awaitApnsToken() async {
    const waits = [
      Duration(milliseconds: 150),
      Duration(milliseconds: 300),
      Duration(milliseconds: 500),
      Duration(milliseconds: 750),
      Duration(milliseconds: 1000),
      Duration(milliseconds: 1000),
      Duration(milliseconds: 1000),
      Duration(milliseconds: 1300),
    ];
    for (var i = 0; i <= waits.length; i++) {
      final apns = await _messaging.getAPNSToken();
      if (apns != null && apns.isNotEmpty) return apns;
      if (i < waits.length) await Future<void>.delayed(waits[i]);
    }
    return null;
  }

  /// Asks for permission (iOS, and Android 13 and later), enables FCM auto-init only once opted
  /// in, waits for the APNs token on iOS, then returns the FCM registration token (or null).
  @override
  Future<String?> requestAndGetToken() async {
    final settings = await _messaging.requestPermission(alert: true, badge: true, sound: true);
    final granted =
        settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
    if (!granted) return null;
    try {
      await _messaging.setAutoInitEnabled(true);
    } catch (_) {}
    if (Platform.isIOS) {
      final apns = await _awaitApnsToken();
      if (apns == null) return null;
    }
    try {
      // ignore: deprecated_member_use
      return await _messaging.getToken();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> deleteToken() async {
    try {
      await _messaging.setAutoInitEnabled(false);
    } catch (_) {}
    // ignore: deprecated_member_use
    await _messaging.deleteToken();
  }
}
