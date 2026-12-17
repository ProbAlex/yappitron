/// Copy for the device list and the remove-device sheet.
abstract final class DevicesStrings {
  static const title = 'Devices';
  static String waitingCount(int n) => 'Devices ($n waiting)';
  static String wantsToJoin(String name) => '"$name" wants to join';
  static const compareAndApprove = 'Compare the code and approve it';
  static const review = 'Review';
  static const yourDevices = 'Your devices';
  static const thisDevice = 'This device';
  static const waiting = 'Waiting for approval';
  static const approved = 'Approved';
  static const removeThisDevice = 'Remove this device';
  static String removeDevice(String name) => 'Remove $name';
  static const newRecoveryKey = 'Create a new recovery key';
  static const oldKeyStops = 'Your old recovery key stops working';
  static const removedDeviceNote =
      'A removed device is signed out and receives nothing more. It stays a member of existing '
      "encrypted chats until the other person's app removes it.";

  // Remove sheet
  static const removeThisDeviceQuestion = 'Remove this device?';
  static String removeDeviceQuestion(String name) => 'Remove "$name"?';
  static const removeThisDeviceBody =
      'You will be signed out here and the local messages on this device are deleted.';
  static const removeOtherBody =
      'It is signed out and its local data stays on it, but it receives nothing more.';
  static const cancel = 'Cancel';
  static const remove = 'Remove';
}
