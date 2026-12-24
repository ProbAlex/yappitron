// Words inside an open chat: banners, the composer, and what shows when something goes wrong.

abstract final class ChatStrings {
  static const searchInChat = 'Search in chat';
  static const searchPrompt = 'Find a message';
  static const searchEmpty = 'No matching messages';
  static const searchLocal = 'Search the history on this device.';
  static const sharedMedia = 'Shared media';
  static const sharedMediaEmpty = 'Nothing shared yet';
  static const sharedMediaHelp = 'Photos, videos, voice messages and files appear here.';
  static const galleryAll = 'All';
  static const galleryPhotos = 'Photos';
  static const galleryVideos = 'Videos';
  static const galleryFiles = 'Files';
  static const galleryVoice = 'Voice';
  static const gone = 'This conversation is no longer available';
  static const declinedBanner = 'This person declined your message request.';
  static String staleBanner(String peer) =>
      'Your encryption keys were reset, so this chat is read-only here. Start a new chat with $peer to talk again.';
  static const startNewChat = 'Start a new chat';
  static String requestBanner(String peer) =>
      '$peer wants to chat. They cannot see when you read this, and live typing stays off until you accept.';
  static const decline = 'Decline';
  static const accept = 'Accept';
  static const tooManyPastedImages = 'Paste up to 10 photos at once.';
  static const pastedImageTooLarge = 'That photo is too large (100 MB maximum).';
  static const tooManyAttachments = 'You can send up to 10 files at once.';
  static const fileTooLarge = 'That file is too large (100 MB maximum).';
  static const couldNotAttach = 'Could not add that file.';
  static const couldNotSend = 'Could not send the message.';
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

  // ----- the screen's header and day chips -----
  static const back = 'Back';
  static const typingNow = 'typing…';
  static const today = 'Today';
  static const yesterday = 'Yesterday';
  static const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  static String newMessages(int n) => n == 1 ? '1 new message' : '$n new messages';
  static const jumpToLatest = 'Jump to latest';

  // ----- empty, loading and request states -----
  static const emptyChat = "Say hello. They'll see you typing.";
  static const emptyGroupChat = 'No messages yet. Say hello.';
  static String requestSummary(String peer) => '$peer wants to chat with you.';
  static const requestHelp = "They can't see when you read messages, and live typing stays off until you accept.";
  static const block = 'Block';
  static String blockTitle(String peer) => 'Block $peer?';
  static const blockBody =
      "They won't be told. They can't message you or add you to groups, and a request they sent is declined.";
  static const blockDone = 'Blocked';

  // ----- composer: reply, edit, undo and failed sends -----
  static String replyingTo(String name) => 'Replying to $name';
  static const replyingToYou = 'Replying to yourself';
  static const cancelReply = 'Cancel reply';
  static const editingMessage = 'Editing message';
  static const cancelEdit = 'Cancel edit';
  static const photo = 'Photo';
  static const sentToast = 'Sent';
  static const undo = 'Undo';
  static const notSent = 'Not sent. Tap to try again.';
  static const retry = 'Retry';
  static const sending = 'Sending';
}
