// Copy for the Notifications settings section (desktop browsers and the native apps).

import 'package:flutter/foundation.dart' show kIsWeb;

abstract final class NotificationsStrings {
  static const navTitle = 'Notifications';
  static const navHelp = 'Alerts for new messages and calls on this device';

  static const onHereTitle = 'Notifications on this device';
  static const statusOn = 'On';
  static const statusOff = 'Turned off';
  static const statusBlocked = kIsWeb
      ? 'Blocked in your browser settings'
      : 'Blocked in your device settings';
  static const statusNotSetUp = 'Not set up on this server';

  static const showSenderTitle = 'Show who sent the message';
  static const showSenderHelp =
      'Off: the notification only says New message. On: it includes their username. '
      'Message text is never included.';

  static const privacyNote = kIsWeb
      ? "Your browser's push service learns that a notification was "
          'sent to this device. It never sees what the message says.'
      : 'Your device push notification service learns that a notification was '
          'sent to this device. It never sees what the message says.';

  static const blocked = kIsWeb
      ? 'Your browser blocked notifications for this site. Allow them in the browser settings, then try again.'
      : 'Notifications are turned off for Yappitron in Settings. Allow them in your device settings, then try again.';
  static const openSettings = 'Open Settings';
  static const declined = 'Notifications stayed off.';
  static const failed = 'Could not turn on notifications. Check your connection and try again.';

  static const promptTitle = 'Turn on notifications';
  static const promptSubtitle = 'Get alerted for new messages and incoming calls.';
  static const promptAction = 'Turn on';
  static const promptDismiss = 'Not now';
}
