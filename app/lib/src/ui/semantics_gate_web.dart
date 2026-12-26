import 'package:web/web.dart' as web;

/// Whether to eagerly force Flutter web's `<flt-semantics>` DOM on at startup.
///
/// Real browser users get zero shadow DOM overhead unless they activate a screen reader (Flutter's
/// accessibility placeholder button still works). Automated browser runs (Playwright sets
/// `navigator.webdriver == true`) and explicit `?e2e` or `YAP_FORCE_SEMANTICS` builds opt in.
bool get shouldForceSemantics {
  if (const bool.fromEnvironment('YAP_FORCE_SEMANTICS')) return true;
  try {
    if (web.window.navigator.webdriver) return true;
  } catch (_) {}
  return Uri.base.queryParameters.containsKey('e2e');
}
