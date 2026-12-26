// Copy for in-app content reporting and moderation notices. Plain and short.

import '../legal_links.dart';

/// One selectable moderation reason, pairing the server wire value with its user-facing label.
typedef ReportReasonOption = ({String code, String label});

abstract final class ModerationStrings {
  static const reportAction = 'Report';
  static const sheetTitle = 'Report';
  static String sheetTitleFor(String target) => 'Report @$target';

  static const explanationWithMessage =
      'Chats are end-to-end encrypted. Sending a report shares the reason you choose and, '
      'if checked below, this message with moderators ($yappSupportEmail). '
      'Reports are reviewed within 24 hours, and abusive accounts are suspended.';

  static const explanationGeneral =
      'Chats are end-to-end encrypted. Sending a report shares the reason you choose and '
      'any details you add with moderators ($yappSupportEmail). '
      'Reports are reviewed within 24 hours, and abusive accounts are suspended.';

  static const reasonHeading = 'Why are you reporting this?';

  static const List<ReportReasonOption> reasons = [
    (code: 'harassment', label: 'Harassment or abuse'),
    (code: 'hate', label: 'Hate speech'),
    (code: 'spam', label: 'Spam or scams'),
    (code: 'ncii', label: 'Nonconsensual intimate imagery'),
    (code: 'csae', label: 'Child safety or exploitation'),
    (code: 'threats', label: 'Threats or violence'),
    (code: 'other', label: 'Other'),
  ];

  static const includeMessage = 'Include this message in the report';
  static const detailsLabel = 'Additional details (optional)';
  static const detailsHint = 'Add any context that helps us review this report';
  static const detailsHelper = 'Up to 2,000 characters. Sent only to moderators.';
  static String alsoBlock(String username) => 'Also block @$username';

  static const submitAction = 'Send report';
  static const submittingAction = 'Sending…';
  static const cancelAction = 'Cancel';

  static const reportSent = 'Report sent. We review reports within 24 hours.';
  static String reportSentBlockFailed(String username) =>
      'Report sent. Could not block @$username right now—try blocking them again.';
  static const reportFailed = 'Could not send the report. Check your connection and try again.';
}
