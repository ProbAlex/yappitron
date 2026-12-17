// Words on the chat list and the account menu. Plain and short.

abstract final class HomeStrings {
  static const appName = 'Yappitron';

  // ----- account menu -----
  static const accountTooltip = 'Account';
  static const menuDevices = 'Devices';
  static String menuDevicesWaiting(int n) => 'Devices ($n waiting)';
  static const menuPreviewsOn = 'Link previews: on';
  static const menuPreviewsOff = 'Link previews: off';
  static const menuLogOut = 'Log out';

  // ----- connection dot -----
  static const online = 'Connected';
  static const connecting = 'Connecting';
  static const offline = 'Offline';

  // ----- list -----
  static const newChat = 'New chat';
  static const messageRequests = 'Message requests';
  static const emptyTitle = 'No conversations yet';
  static const emptyMessage = 'Start one with a friend\'s username. Everything you send is end-to-end encrypted.';
  static const pickAChat = 'Pick a chat on the left, or start a new one.';
  static const noMessagesYet = 'No messages yet';
  static const declined = 'Declined';
  static const readOnly = 'Read-only';
  static const you = 'You: ';
  static String typingDraft(String text) => 'typing: $text';
  static const wantsToChat = 'wants to chat with you';
  static String declineTooltip(String who) => 'Decline $who';
  static String acceptTooltip(String who) => 'Accept $who';

  // ----- a device waiting to join -----
  static String newDevice(String name) => 'New device: "$name"';
  static const newDeviceSubtitle = 'Wants to join your account';
  static const review = 'Review';

  // ----- new chat dialog -----
  static const newChatTitle = 'New chat';
  static const usernameLabel = 'Their username';
  static const cancel = 'Cancel';
  static const startChat = 'Start chat';

  // ----- link previews switch -----
  static const previewsTitle = 'Show link previews?';
  static const previewsBody =
      'When you send a link, your app asks the Yappitron server to load that page, so a card with '
      'its title, summary and picture can ride along with your message.\n\n'
      '• The server sees the link, but not who you send it to. It keeps nothing.\n'
      '• The card is encrypted like the rest of the message.\n'
      '• The person you send it to never contacts the site, so the site never learns their address.\n\n'
      'Leave it off and links still open when tapped. Nothing about them reaches the server.';
  static const previewsKeepOff = 'Keep off';
  static const previewsTurnOn = 'Turn on';
}
