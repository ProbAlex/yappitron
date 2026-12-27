// Web implementation of browser back-button history and viewport reset helpers.
// Never places conversation IDs or sensitive data in the URL or history state.

import 'dart:js_interop';

import 'package:web/web.dart' as web;

@JS('yapResetViewport')
external JSFunction? get _yapResetViewport;

JSFunction? _popstateListener;
int _pushedDepth = 0;
int _ignorePopCount = 0;
bool _handlingPopstate = false;

/// Attaches a `popstate` listener that delegates browser Back presses to [onBack].
/// Replacing an existing handler cleanly removes the prior listener.
void initWebBackHandler(bool Function() onBack) {
  final prev = _popstateListener;
  if (prev != null) {
    web.window.removeEventListener('popstate', prev);
    _popstateListener = null;
  }
  final listener = ((web.Event _) {
    if (_ignorePopCount > 0) {
      _ignorePopCount--;
      return;
    }
    if (_pushedDepth > 0) {
      _pushedDepth--;
    }
    _handlingPopstate = true;
    try {
      onBack();
    } finally {
      _handlingPopstate = false;
    }
  }).toJS;
  _popstateListener = listener;
  web.window.addEventListener('popstate', listener);
}

/// Pushes an opaque history entry for an in-app route transition without exposing
/// any conversation IDs or sensitive parameters in the URL or history payload.
void pushWebRouteState() {
  try {
    final loc = web.window.location;
    final url = '${loc.pathname}${loc.search}';
    web.window.history.pushState({'yapNav': true}.jsify(), '', url);
    _pushedDepth++;
  } catch (_) {
    // Ignore restricted/opaque origins where pushState is disallowed.
  }
}

/// Pops a previously pushed history entry when navigating back via an in-app button.
/// Guarded so the resulting `popstate` event does not trigger a second pop, and returns
/// immediately when already unwinding from a browser `popstate` event.
void popWebRouteState() {
  if (_handlingPopstate || _pushedDepth <= 0) return;
  _pushedDepth--;
  _ignorePopCount++;
  try {
    web.window.history.back();
  } catch (_) {
    if (_ignorePopCount > 0) _ignorePopCount--;
  }
}

/// Invokes `globalThis.yapResetViewport()` (defined in `web/yap_viewport.js`) to
/// reset document scroll and refresh Flutter's viewport metrics.
void resetWebViewport() {
  try {
    _yapResetViewport?.callAsFunction();
  } catch (_) {
    // Ignore if yap_viewport.js has not loaded or is unavailable.
  }
}
