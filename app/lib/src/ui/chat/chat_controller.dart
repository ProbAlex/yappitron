// What a chat screen lets its descendants ask for: reply, edit, jump to a message and react. The
// chat screen implements [ChatActions]; the bubbles and the action menu (a later task) reach it
// through [ChatActionsScope], so they do not need the screen's state.

import 'package:flutter/widgets.dart';

import '../../state/models.dart';

abstract class ChatActions {
  /// Quote [m] in the composer and send the next message as a reply to it.
  void startReply(ChatMessage m);

  /// Load [m] into the composer for editing (only when it can still be edited).
  void startEdit(ChatMessage m);

  /// Scroll to the message with this sequence number and flash it.
  void scrollToSeq(int seq);

  /// Toggle my reaction [emoji] on [m]: adds it, or removes it when it is already mine.
  void react(ChatMessage m, String emoji);
}

/// Provides [ChatActions] to everything under a chat screen.
class ChatActionsScope extends InheritedWidget {
  const ChatActionsScope({
    super.key,
    required this.actions,
    required super.child,
  });

  final ChatActions actions;

  /// The actions of the nearest chat screen, or null outside one.
  static ChatActions? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatActionsScope>()?.actions;

  @override
  bool updateShouldNotify(ChatActionsScope oldWidget) =>
      actions != oldWidget.actions;
}

/// The reaction to send when [emoji] is tapped on a message: null removes my reaction when it is
/// already [emoji], otherwise [emoji] is the new reaction. One reaction per person.
String? nextReaction(ChatMessage m, String emoji, String? me) {
  final mine = me == null ? null : m.reactions[me];
  return mine == emoji ? null : emoji;
}
