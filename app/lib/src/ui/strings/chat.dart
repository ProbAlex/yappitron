// Words inside an open chat: banners, the composer, and what shows when something goes wrong.

abstract final class ChatStrings {
  static const gone = 'This conversation is no longer available';
  static const declinedBanner = 'This person declined your message request.';
  static String staleBanner(String peer) =>
      'Your encryption keys were reset, so this chat is read-only here. Start a new chat with $peer to talk again.';
  static const startNewChat = 'Start a new chat';
  static String requestBanner(String peer) =>
      '$peer wants to chat. They cannot see when you read this, and live typing stays off until you accept.';
  static const decline = 'Decline';
  static const accept = 'Accept';
  static const couldNotSendFile = 'Could not send the file';
  static const chatMenuTooltip = 'Chat menu';

  // ----- the dialog that asks before files go out -----
  static String sendTo(String peer) => 'Send to $peer';
  static String moreFiles(int n) => 'and $n more';
  static const captionLabel = 'Caption (optional)';
  static const cancel = 'Cancel';
  static const send = 'Send';

  // ----- composer -----
  static const readOnlyHint = 'Read-only';
  static const acceptToReply = 'Accept the request to reply';
  static String messageHint(String peer) => 'Message $peer';
  static const attachTooltip = 'Attach a photo, video or file';
  static const sendTooltip = 'Send';

  // ----- message labels (read out by screen readers) -----
  static String saidByMe(String text) => 'You said: $text';
  static String saidByThem(String text) => 'They said: $text';

  // ----- deleted, edited and replied-to messages -----
  static const deleted = 'Message deleted';
  static const originalGone = 'Original message not available';
  static const edited = 'edited';
  static const copied = 'Copied';

  // ----- refusals when a message action is not allowed -----
  static const notFound = 'That message is no longer here.';
  static const notYours = 'You can only change your own messages.';
  static const editClosed = 'You can only edit a message for 15 minutes after you send it.';
  static const undoClosed = 'You can only undo a message for 5 seconds after you send it.';
  static const emptyEdit = 'A message cannot be empty.';
  static const pickOneEmoji = 'Pick one emoji.';
  static const tooLong = 'That message is too long (4000 characters at most).';
}
