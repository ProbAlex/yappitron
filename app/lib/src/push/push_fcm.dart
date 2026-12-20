// Firebase Cloud Messaging for the iOS and Android apps. Loaded lazily by push_registrar_io.dart.
// Foreground messages are ignored on purpose: the app is open, so the chat shows the message.

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'push_base.dart';

/// Starts Firebase with the build's values (no config files) and returns the port.
Future<FcmPort> startFcm({
  required String apiKey,
  required String appId,
  required String senderId,
  required String projectId,
}) async {
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(
      options: FirebaseOptions(apiKey: apiKey, appId: appId, messagingSenderId: senderId, projectId: projectId),
    );
  }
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

  /// Asks for permission (iOS, and Android 13 and later), then returns the token, or null.
  @override
  Future<String?> requestAndGetToken() async {
    final settings = await _messaging.requestPermission(alert: true, badge: true, sound: true);
    final granted =
        settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
    if (!granted) return null;
    try {
      // ignore: deprecated_member_use
      return await _messaging.getToken();
    } catch (_) {
      // iOS: the APNs token is not ready yet. The next launch registers again.
      return null;
    }
  }

  @override
  // ignore: deprecated_member_use
  Future<void> deleteToken() => _messaging.deleteToken();
}
