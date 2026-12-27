// Push notifications on this device, platform-neutral parts: the registrar interface, what a
// registration looks like, the desktop-browser gate and the body the server expects. The app
// logic is in state/app_state_push.dart; the platform code is behind push_registrar.dart.

/// What the platform says about notifications for this app or browser.
enum PushPermission { granted, denied, prompt, unavailable }

/// The settings the app needs before it can subscribe: the server's public VAPID key (web) and
/// whether native FCM or direct iOS APNs push is enabled on the server.
class PushConfig {
  const PushConfig({this.vapidPublic, this.fcm = false, this.apns = false});
  final String? vapidPublic;
  final bool fcm;
  final bool apns;
}

/// A subscription this device can hand to the server. The server takes a [WebPushRegistration]
/// as `kind: "web"`, an [FcmRegistration] as `kind: "fcm"`, and an [ApnsRegistration] as
/// `kind: "apns"`.
sealed class PushRegistration {
  const PushRegistration();
}

/// A browser push subscription. Keys are base64url without padding, as the server reads them.
class WebPushRegistration extends PushRegistration {
  const WebPushRegistration({required this.endpoint, required this.p256dh, required this.auth});
  final String endpoint;
  final String p256dh;
  final String auth;
}

/// A Firebase Cloud Messaging token from the iOS or Android app.
class FcmRegistration extends PushRegistration {
  const FcmRegistration({required this.token, required this.platform});
  final String token;

  /// `ios` or `android`.
  final String platform;
}

/// A direct Apple Push Notification service device token from the iOS app.
class ApnsRegistration extends PushRegistration {
  const ApnsRegistration({required this.token, required this.sandbox});
  final String token;
  final bool sandbox;
}

/// The platform side. [supported] is false wherever pushes cannot work here (phones and tablets
/// in a browser, unconfigured native builds, tests), and then the settings row is not shown.
abstract interface class PushRegistrar {
  bool get supported;

  Future<PushPermission> permission();

  /// Ask for permission if it is not decided yet, then subscribe. Returns null when permission
  /// is not granted. Must be the first thing that runs after a tap on the settings switch.
  Future<PushRegistration?> subscribe(PushConfig cfg);

  /// Drop this device's subscription with the platform.
  Future<void> unsubscribe();

  /// Chat ids the person asked to open from a notification (one at a time, buffered until listened).
  Stream<String> get onOpenChat;

  /// A subscription the platform replaced by itself (native token refresh). Empty on web.
  Stream<PushRegistration> get onRefresh;
}

/// Optional platform capabilities for native registrars that know whether the server's FCM /
/// direct APNs flags work on this OS, and can coordinate foreground conversation suppression and
/// badge clearing.
abstract interface class ApnsAwarePushRegistrar implements PushRegistrar {
  bool acceptsServerConfig({required bool fcm, required bool apns});
  Future<void> setActiveConversation(String? conversationId);
  Future<void> clearBadge();
}

/// Desktop browsers get notifications. Phones and tablets do not: the setting is not offered
/// there at all. A phone or tablet is recognised by its user agent, by the browser's own mobile
/// flag, or by a coarse pointer (a finger) on a narrow window. A touch Mac (iPad in desktop mode)
/// reports a Mac user agent with a coarse pointer, so that is a tablet too.
bool isDesktopBrowser({
  required String userAgent,
  required bool hasCoarsePointer,
  required double width,
  required bool uaMobile,
}) {
  if (uaMobile) {
    return false;
  }
  final mobileUa = RegExp(r'Android|iPhone|iPad|iPod|Mobile|Tablet|Silk|Kindle', caseSensitive: false);
  if (mobileUa.hasMatch(userAgent)) {
    return false;
  }
  if (hasCoarsePointer && (width < 900 || userAgent.contains('Macintosh'))) {
    return false;
  }
  return true;
}

/// The body of `PUT /api/v1/push/subscription` for [reg].
Map<String, Object?> pushSubscriptionBody(
  PushRegistration reg, {
  required bool showSender,
  required Map<String, int> muted,
}) => switch (reg) {
  WebPushRegistration r => {
    'kind': 'web',
    'endpoint': r.endpoint,
    'p256dh': r.p256dh,
    'auth': r.auth,
    'show_sender': showSender,
    'muted': muted,
  },
  FcmRegistration r => {
    'kind': 'fcm',
    'token': r.token,
    'platform': r.platform,
    'show_sender': showSender,
    'muted': muted,
  },
  ApnsRegistration r => {
    'kind': 'apns',
    'token': r.token,
    'sandbox': r.sandbox,
    'show_sender': showSender,
    'muted': muted,
  },
};

/// What the iOS and Android side needs from Firebase. Implemented in push_fcm.dart (deferred).
abstract interface class FcmPort {
  Stream<String> get openedChats;
  Stream<String> get tokenRefresh;
  Future<PushPermission> permissionState();
  Future<String?> requestAndGetToken();
  Future<void> deleteToken();
}
