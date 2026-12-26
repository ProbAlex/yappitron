// Coordinates selecting a conversation inside HomeScreen's wide two-pane shell
// from outside HomeScreen (e.g. PushOpenHandler, StaleBar), keyed per YapApp
// instance so tests never leak state across runs.

import '../state/app_state.dart';

typedef WideOpenHandler = bool Function(String conversationId);

final Map<YapApp, WideOpenHandler> _wideOpeners = <YapApp, WideOpenHandler>{};

/// Registers a handler invoked when an external surface wants to open a chat
/// inside [HomeScreen]'s detail pane. Returns true if the shell handled it
/// (wide layout); false if the caller should push a full-screen [ChatScreen].
void registerWideChatOpener(YapApp app, WideOpenHandler handler) {
  _wideOpeners[app] = handler;
}

void unregisterWideChatOpener(YapApp app, WideOpenHandler handler) {
  if (_wideOpeners[app] == handler) {
    _wideOpeners.remove(app);
  }
}

/// Attempts to open [conversationId] inside the active wide two-pane shell for
/// [app]. Returns true if handled in-place; false if compact/single-pane.
bool openConversationInShell(YapApp app, String conversationId) {
  final opener = _wideOpeners[app];
  if (opener == null) return false;
  return opener(conversationId);
}
