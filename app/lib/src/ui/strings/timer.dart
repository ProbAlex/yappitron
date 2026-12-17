// Disappearing messages: the timer choices, the chip in the chat header, and the lines the chat
// shows when someone changes the timer. Plain and short. Keep it that way when editing.

abstract final class TimerStrings {
  static const off = 'Off';
  static const hour = '1 hour';
  static const day = '1 day';
  static const week = '1 week';
  static const fourWeeks = '4 weeks';

  /// The name of a timer in seconds (0 is off).
  static String label(int seconds) => switch (seconds) {
    0 => off,
    3600 => hour,
    86400 => day,
    604800 => week,
    2419200 => fourWeeks,
    _ => '$seconds seconds',
  };

  /// The chip in the chat header, when a timer is on.
  static String chip(int seconds) => 'Messages disappear after ${label(seconds).toLowerCase()}';

  static String turnedOn(String who, String timer) => '$who turned on disappearing messages: ${timer.toLowerCase()}';
  static String turnedOff(String who) => '$who turned off disappearing messages';
  static const timerOnlyHere = 'Only this chat';
}
