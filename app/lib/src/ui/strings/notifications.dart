// Copy for the Notifications settings section (desktop browsers and the native apps).

abstract final class NotificationsStrings {
  static const navTitle = 'Notifications';
  static const navHelp = 'Alerts for new messages and calls on this device';

  static const onHereTitle = 'Notifications on this device';
  static const statusOn = 'On';
  static const statusOff = 'Turned off';
  static const statusBlocked = 'Blocked in your browser settings';
  static const statusNotSetUp = 'Not set up on this server';

  static const showSenderTitle = 'Show who sent the message';
  static const showSenderHelp =
      'Off: the notification only says New message. On: it includes their username. '
      'Message text is never included.';

  static const privacyNote =
      "Your browser's push service, or Google or Apple in the apps, learns that a notification was "
      'sent to this device. It never sees what the message says.';

  static const blocked =
      'Your browser blocked notifications for this site. Allow them in the browser settings, then try again.';
  static const declined = 'Notifications stayed off.';
  static const failed = 'Could not turn on notifications. Check your connection and try again.';
}
