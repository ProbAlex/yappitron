/// Copy for the screens of a device that is waiting for approval, and for the recovery key
/// dialogs (create, show, enter, approve).
abstract final class LinkStrings {
  static const restoreHistoryKey = 'Restore your history key';
  static const approveThisDevice = 'Approve this device';
  static const restoreBody =
      'This device is signed in but is missing the key that unlocks your message history. '
      'Enter your recovery key to restore it.';
  static const newDeviceBody =
      'You are signed in as a new device. For your safety it cannot read any messages '
      'until a device you already use approves it.';
  static const steps =
      '1. Open Yappitron on one of your other devices.\n'
      '2. Tap the notice about a new device and compare this code:';
  static const compareCodes = 'Approve only if the codes are exactly the same.';
  static const waitingForApproval = 'Waiting for approval';
  static const enterRecoveryKey = 'Enter recovery key';
  static const lostOtherDevices = 'I lost my other devices';
  static const logOut = 'Log out';
  static const deviceCodeLabel = 'Device code';

  // Recovery key entry
  static const recoveryKey = 'Recovery key';
  static const recoveryKeyHint = 'ABCD-EFGH-IJKL-...';
  static const enterRecoveryKeyRestore =
      'Enter the recovery key you saved when you created your account. It unlocks your '
      'message history on this device. Your other devices are not affected.';
  static const enterRecoveryKeyReplace =
      'Enter the recovery key you saved when you created your account.\n\n'
      'This device becomes your only device and your other devices are signed out. '
      'Your old chats stay readable here, but to message someone again you start a new chat with them.';
  static const restore = 'Restore';
  static const cancel = 'Cancel';

  // New recovery key (shown once)
  static const saveRecoveryKey = 'Save your recovery key';
  static const recoveryKeyWarning =
      'If you ever lose all your devices, this key is the only way to get your message history back. '
      'We cannot show it again and nobody can recover it for you.';
  static const recoveryKeyStoreHint =
      'Copy it somewhere safe, like a password manager or a printed page.';
  static const copy = 'Copy';
  static const copied = 'Copied';
  static const savedRecoveryKey = 'I have saved my recovery key';
  static const continueButton = 'Continue';

  // Approving another device
  static String approveTitle(String name) => 'Approve "$name"?';
  static const checkCodeOnNewDevice =
      'Check that this code is exactly the same on the new device:';
  static const approveWarning =
      'Only approve a device you set up yourself, right now. An approved device can '
      'read all of your messages and history.';
  static const reject = 'Reject';
  static const notNow = 'Not now';
  static const codesMatchApprove = 'Codes match: approve';
}
