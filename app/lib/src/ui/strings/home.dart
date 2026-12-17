// Words on the chat list and the account menu. Plain and short.

abstract final class HomeStrings {
  static const appName = 'Yappitron';
  static const title = 'Chats';

  // ----- account menu -----
  static const accountTooltip = 'Account';
  static const menuDevices = 'Devices';
  static String menuDevicesWaiting(int n) => 'Devices ($n waiting)';
  static const menuPreviewsOn = 'Link previews: on';
  static const menuPreviewsOff = 'Link previews: off';
  static const menuLogOut = 'Log out';

  // ----- connection pill (shown only when not connected) -----
  static const online = 'Connected';
  static const connecting = 'Reconnecting';
  static const offline = 'Offline';

  // ----- compose -----
  static const composeTooltip = 'New message';
  static const menuNewMessage = 'New message';
  static const menuNewGroup = 'New group';
  static const startAChat = 'Start a chat';

  // ----- search and filters -----
  static const searchHint = 'Search chats';
  static String noSearchResults(String query) => 'Nothing matches "$query".';
  static const noSearchTitle = 'No matches';
  static const emptyUnread = 'No unread messages';
  static const emptyUnreadMessage = 'Chats with new messages show up here.';
  static const emptyGroups = 'No group chats yet';
  static const emptyGroupsMessage = 'Groups you are in show up here.';
  static const emptyRequests = 'No message requests';
  static const emptyRequestsMessage =
      'People who write to you first show up here until you accept.';

  // ----- list -----
  static const messageRequests = 'Message requests';
  static const emptyTitle = 'No conversations yet';
  static const emptyMessage =
      'Start one with a friend\'s username. Everything you send is end-to-end encrypted.';
  static const selectChat = 'Select a chat';
  static const selectChatMessage =
      'Pick a chat from the list, or start a new one.';
  static const noMessagesYet = 'No messages yet';
  static const declined = 'Declined';
  static const readOnly = 'Read-only';
  static const you = 'You: ';
  static const typingIndicator = 'typing...';
  static const wantsToChat = 'wants to chat with you';
  static const photo = 'Photo';
  static const video = 'Video';
  static const voiceMessage = 'Voice message';
  static const audio = 'Audio';
  static const pinnedLabel = 'Pinned';
  static const mutedLabel = 'Muted';
  static String unreadCount(int n) =>
      n == 1 ? '1 unread message' : '$n unread messages';
  static const markedUnreadLabel = 'Marked as unread';
  static String moreActions(String who) => 'More actions for $who';
  static String rowLabel(String who) => 'Open the chat with $who';
  static String declineTooltip(String who) => 'Decline $who';
  static String acceptTooltip(String who) => 'Accept $who';
  static String blockTooltip(String who) => 'Block $who';
  static const acceptAction = 'Accept';
  static const declineAction = 'Decline';
  static const blockAction = 'Block';
  static const leaveShort = 'Leave';
  static const cancel = 'Cancel';
  static const clearSearch = 'Clear search';

  // ----- time in the row -----
  static const yesterday = 'Yesterday';
  static const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  // ----- new message and new group flows (until the new-message sheet replaces them) -----
  static const newChatTitle = 'New chat';
  static const usernameLabel = 'Their username';
  static const startChat = 'Start chat';

  // ----- a device waiting to join -----
  static String newDevice(String name) => 'New device: "$name"';
  static const newDeviceSubtitle = 'Wants to join your account';
  static const review = 'Review';
}
