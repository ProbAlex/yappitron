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

  // ----- composer -----
  static const readOnlyHint = 'Read-only';
  static const acceptToReply = 'Accept the request to reply';
  static String messageHint(String peer) => 'Message $peer';
  static const attachTooltip = 'Attach a photo, video or file';
  static const sendTooltip = 'Send';

  // ----- message labels (read out by screen readers) -----
  static String saidByMe(String text) => 'You said: $text';
  static String saidByThem(String text) => 'They said: $text';
}
