// Pinned messages: the message menu labels, the bar over the chat, the pin mark on a bubble and
// the sheet that lists every pin. Plain and short.

abstract final class PinStrings {
  static const pin = 'Pin message';
  static const unpin = 'Unpin message';

  /// Read by screen readers for the small pin mark on a pinned message.
  static const pinned = 'Pinned';

  static const pinnedMessages = 'Pinned messages';
  static String count(int n) => '$n pinned';

  /// Accessible name of the bar: which message it shows and who wrote it.
  static String barLabel(String sender, String preview) =>
      'Pinned message from $sender: $preview';

  /// Accessible name of the count button that opens the sheet.
  static String openPinned(int n) =>
      n == 1 ? 'Open pinned message' : 'Open $n pinned messages';

  /// Accessible name of one row in the pinned messages sheet.
  static String rowLabel(String sender, String preview, String time) =>
      '$sender, $preview, $time';

  /// Tooltip and accessible name of one row's unpin button.
  static String unpinFrom(String sender, String preview) =>
      'Unpin message from $sender: $preview';

  static const pinnedEmpty = 'No pinned messages';
}
