// The "New message" sheet: one place to start a chat or a group. Plain and short.

abstract final class NewMessageStrings {
  static const title = 'New message';
  static const groupTitle = 'New group';
  static const cancel = 'Cancel';
  static const send = 'Send';
  static const sendFailed =
      'Couldn\'t send. Check your connection and try again.';

  // ----- the To: field -----
  static const toPrefix = 'To:';
  static const toLabel = 'Their username';
  static String removeChip(String name) => '$name, remove';
  static String addRow(String name) => 'Add @$name';
  static String addRowChecking(String name) => 'Checking @$name';
  static const checking = 'Checking…';
  static const addMoreHint = 'Add more people to make a group';
  static const requestNote =
      'They\'ll see this as a request until they accept.';
  static const groupName = 'Group name (optional)';
  static String count(int n, int max) => '$n of $max';
  static const capReached = 'A group can have up to 10 people, including you.';
  static String added(String name) => 'Added $name.';
  static String removed(String name) => 'Removed $name.';
  static String alreadyAdded(String name) => '$name is already here.';
  static const ownName = 'That\'s your own username.';

  // ----- lookup failures: one neutral line for every "no" -----
  static const notFound =
      'We can\'t find anyone like that, or they don\'t take messages from new people.';
  static const checkFailed =
      'Couldn\'t check that name right now. Check your connection and try again.';

  // ----- group mode re-check -----
  static const refusedInGroup = 'Can\'t be added to a group';
  static const unknownInGroup =
      'Couldn\'t check this person. Remove them and add them again.';

  // ----- suggestions -----
  static const recent = 'Recent';
  static const fromGroups = 'From your groups';

  // ----- subtitles -----
  static const subtitleEmpty = 'Add someone to start';
  static const subtitleDirect = 'Direct chat';
  static const subtitleGroup = 'Group chat';

  // ----- thread and composer -----
  static const emptyTitle = 'Say hello.';
  static const emptyMessage = 'They\'ll see you typing.';
  static const messageGroup = 'Message the group';
  static String messageTo(String name) => 'Message $name';
  static const messageGeneric = 'Message';
}
