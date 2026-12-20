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
  static const reply = 'Reply';
  static const copyText = 'Copy text';
  static const copyLink = 'Copy link';
  static const selectText = 'Select text';
  static const copyImage = 'Copy image';
  static const saveImage = 'Save image';
  static const images = 'Images';
  static const edit = 'Edit';
  static const seenBy = 'Seen by';
  static const deleteForMe = 'Delete for me';
  static const deleteForEveryone = 'Delete for everyone';
  static const deleteForEveryoneHelp = 'This removes the message from everyone’s chat. Someone may have saved it, taken a screenshot, or used a modified app that keeps it.';
  static const actionFailed = 'Could not complete this action. Try again.';
  static const done = 'Done';
  static const message = 'Message';
  static const removeFromGroup = 'Remove from group';

  static String reactWith(String emoji) => 'React with ${reactionNames[emoji] ?? emoji}';
}
