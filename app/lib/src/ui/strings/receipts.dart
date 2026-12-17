/// Copy for read and delivered receipts. Plain and short; see docs/DESIGN_SYSTEM.md section 11.
abstract final class ReceiptStrings {
  static const sent = 'Sent';
  static const delivered = 'Delivered';
  static const read = 'Read';

  /// Group summary under my latest message: "Seen by 2 of 4".
  static String seenBy(int n, int total) => 'Seen by $n of $total';

  /// Group summary when nobody has read it yet: "Delivered to 3 of 4".
  static String deliveredTo(int n, int total) => 'Delivered to $n of $total';

  static const sheetTitle = 'Message status';
  static const readHeading = 'Read';
  static const deliveredHeading = 'Delivered';
  static const pendingHeading = 'Not delivered yet';

  /// Settings help text for the read receipts switch. Read receipts also tell people that the
  /// message arrived, so the text says so.
  static const readReceiptsHelp =
      'Read receipts also show that a message arrived.';

  /// Settings help text for the delivered receipts switch.
  static const deliveredReceiptsHelp =
      'Delivered receipts show that a message reached your device.';
}
