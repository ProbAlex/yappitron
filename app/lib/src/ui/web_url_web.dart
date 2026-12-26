import 'package:web/web.dart' as web;

/// Replaces the browser URL with `/` after consuming an invite path (`/@username`) so refreshing
/// the page does not reopen the invite dialog.
void clearWebInvitePath() {
  try {
    web.window.history.replaceState(null, '', '/');
  } catch (_) {
    // History API may be unavailable on opaque or restricted origins.
  }
}
