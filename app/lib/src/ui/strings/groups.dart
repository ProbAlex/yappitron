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
  static const nameTooLong = 'The name is too long (64 characters at most).';
  static const groupFallback = 'Group';
  static const groupGone = 'This group is no longer here';

  // ----- new group -----

  static const newGroup = 'New group';
  static const newGroupTooltip = 'Start a group';
  static const addPeople = 'Add people';
  static const addUsername = 'Add a username';
  static const addUsernameButton = 'Add';
  static const groupNameOptional = 'Group name (optional)';
  static const createGroup = 'Create group';
  static const pickPeople = 'Add 2 to 9 people to start.';
  static String peopleChosen(int n) => n == 1 ? '1 person chosen. Add at least one more.' : '$n people chosen.';
  static String removeChip(String who) => 'Take $who off the list';

  // ----- chat list and chat -----

  static String membersCount(int n) => n == 1 ? '1 member' : '$n members';
  static String typingOne(String a) => '$a is typing';
  static String typingTwo(String a, String b) => '$a and $b are typing';
  static String typingThree(String a, String b, String c) => '$a, $b and $c are typing';
  static String typingMany(String a, String b, int others) => '$a, $b and $others others are typing';
  static String indicatorTyping(String who) => '$who is typing…';
  static String typingDraft(String who, String text) => '$who is typing: $text';
  static const you = 'You';
  static const noMessagesYet = 'No messages yet';
  static String invitedYou(String creator, String title) => '$creator invited you to $title';
  static String withPeople(String names) => 'With $names';
  static String inviteBanner(String creator, String title) => '$creator invited you to $title. Accept to join the chat.';
  static const removedLine = 'You are no longer in this group';
  static const removedBanner = 'You are no longer in this group. You can still read what was sent before, but not reply.';
  static const composerHint = 'Message the group';

  // ----- group info -----

  static const groupInfo = 'Group info';
  static const name = 'Name';
  static const renameGroup = 'Rename group';
  static const groupNameField = 'Group name';
  static const save = 'Save';
  static const clearName = 'Clear the name';
  static const members = 'Members';
  static const addMember = 'Add a member';
  static const addMemberTitle = 'Add a member';
  static const addMemberField = 'Their username';
  static const add = 'Add';
  static const cancel = 'Cancel';
  static const youSuffix = '(you)';
  static const creator = 'Creator';
  static const stateJoined = 'Joined';
  static const stateInvited = 'Invited';
  static const stateLeft = 'Left';
  static const stateDeclined = 'Declined';
  static const stateRemoved = 'Removed';
  static String removeMemberTooltip(String who) => 'Remove $who';
  static String removeMemberTitle(String who) => 'Remove $who from the group?';
  static const removeMemberBody = 'They stop getting new messages. Everyone else sees that they were removed.';
  static const remove = 'Remove';
  static const leaveGroup = 'Leave group';
  static const leaveGroupTitle = 'Leave this group?';
  static const leaveGroupBody = 'You stop getting new messages from it. The people in it see that you left.';
  static const leave = 'Leave';
  static const shareTyping = 'Share what I type';
  static const shareTypingHelp = 'Only changes what others see of you.';
  static const chatSettings = 'Chat settings';
}
