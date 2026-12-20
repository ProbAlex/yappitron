// Copy for the chat menus: delete, undo, mute, mark unread, pin and block. Plain and short.

abstract final class ChatActionStrings {
  // ----- delete

  static String deleteConfirm(String name) =>
      'Delete this chat? It disappears on all your devices. $name can still message you.';
  static const deleteConfirmAction = 'Delete';
  static const groupDeleteConfirm =
      'Leave and delete this group? It disappears on all your devices. You will not get new messages from it.';
  static const groupDeleteAction = 'Leave and delete';
  static const deleteChat = 'Delete chat';
  static const leaveGroup = 'Leave group';
  static const chatDeleted = 'Chat deleted.';
  static const undo = 'Undo';

  // ----- block

  static String blockConfirm(String name) =>
      "Block $name? They won't be told. They can't start chats with you, add you to groups or call you.";
  static const blockAction = 'Block';
  static const blockAndDeleteAction = 'Block and delete';
  static const unblock = 'Unblock';
  static String blockedToast(String name) => 'Blocked $name.';
  static String unblockedToast(String name) => '$name is unblocked.';
  static String blockedNotice(String name) => '$name is blocked.';
  static String hiddenFromBlocked(String name) =>
      'Messages from $name are hidden. Unblock them to see them again.';

  // ----- mute

  static const chatSettings = 'Chat settings';
  static const muteTitle = 'Mute';
  static const unmute = 'Unmute';
  static const mute1Hour = '1 hour';
  static const mute8Hours = '8 hours';
  static const mute1Day = '1 day';
  static const mute1Week = '1 week';
  static const muteForever = 'Until I turn it back on';
  static const mutedUntilOff = 'Muted until you turn it back on';
  static String mutedUntil(String time) => 'Muted until $time';

  // ----- read, pin

  static const markUnread = 'Mark as unread';
  static const markRead = 'Mark as read';
  static const pin = 'Pin';
  static const unpin = 'Unpin';

  // ----- home filters

  static const filterAll = 'All';
  static const filterUnread = 'Unread';
  static const filterGroups = 'Groups';
  static const filterRequests = 'Requests';
}
