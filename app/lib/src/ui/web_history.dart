// Browser history & viewport integration for mobile web navigation.
// Conditional export: no-ops on native platforms, History API + viewport reset on web.

export 'web_history_stub.dart'
    if (dart.library.js_interop) 'web_history_web.dart';
