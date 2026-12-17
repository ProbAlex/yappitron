// Every user-visible string of the group chat feature. Plain, warm and short.

abstract final class GroupStrings {
  // ----- system lines (written by the sender, shown in the chat) -----

  static String sysCreated(String who) => '$who created the group';
  static String sysAdded(String who, String added) => '$who added $added';
  static String sysRemoved(String who, String removed) => '$who removed $removed';
  static String sysLeft(String who) => '$who left the group';
  static String sysRenamed(String who, String name) => '$who renamed the group to $name';
  static String sysClearedName(String who) => '$who removed the group name';

  // ----- errors shown to the person -----

  static const needTwoToNine = 'A group needs 2 to 9 other people.';
  static const cannotAddYourself = 'You are already in this group.';
  static String alreadyInGroup(String who) => '$who is already in this group.';
  static String noDeviceReady(String who) => '$who has no device ready yet. Ask them to open the app first.';
  static const groupBusy = 'The group keeps changing. Try again in a moment.';
  static const notAGroup = 'This is not a group.';
  static const acceptFirst = 'Accept the invitation to reply.';
  static const readOnlyGroup = 'You cannot send messages to this group any more.';
  static const groupFallback = 'Group';
}
