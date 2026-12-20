// Copy for the action menu: its own labels, the reaction names and the screen reader text.
// Plain and short. Menu items for chats and people live in chat_actions.dart and group.dart.

abstract final class MenuStrings {
  /// The name of the menu route, read by screen readers when it opens.
  static const routeName = 'Actions';

  /// The first row of a submenu, which goes back to the list above.
  static const back = 'Back';

  /// Tooltip of the "..." button on a target, when it has no name of its own.
  static const moreActions = 'More actions';

  /// The reaction names, read by screen readers. Same order as [YapReactionBar.defaultEmojis].
  static const reactionNames = <String, String>{
    '👍': 'Thumbs up',
    '❤️': 'Heart',
    '😂': 'Laughing',
    '😮': 'Surprised',
    '😢': 'Crying',
    '🙏': 'Thank you',
  };

  /// Group member rows.
  static const message = 'Message';
  static const removeFromGroup = 'Remove from group';

  static String reactWith(String emoji) => 'React with ${reactionNames[emoji] ?? emoji}';
}
