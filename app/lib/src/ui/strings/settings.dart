// Every word the settings screens, the chat settings sheet and the app lock show. Plain, short
// sentences. Each setting has a title and one sentence saying what it changes and who sees it.

abstract final class SettingsStrings {
  // ---- general
  static const settings = 'Settings';
  static const done = 'Done';
  static const cancel = 'Cancel';
  static const save = 'Save';
  static const continueAction = 'Continue';
  static const retry = 'Try again';
  static const loadFailed = 'Could not load this. Check your connection and try again.';
  static const saveFailed =
      'Could not save. Your change stays on this device and is sent again when you are back online.';
  static const menuEntry = 'Settings';
  static const chatSettingsMenu = 'Chat settings';
  static const onlyThisDevice = 'Stays on this device. It is not synced to your other devices.';
  static const changesOnlyWhatISend = 'This only changes what I send. It does not change what I see from others.';

  // ---- section names (navigation)
  static const privacy = 'Privacy';
  static const privacyNav = 'Who can reach you, typing and receipts';
  static const chats = 'Chats';
  static const chatsNav = 'Defaults, sending and history';
  static const media = 'Media';
  static const mediaNav = 'Downloads and photo details';
  static const appearance = 'Appearance';
  static const appearanceNav = 'Theme, text size and motion';
  static const security = 'Security';
  static const securityNav = 'PIN, screen and devices';
  static const calls = 'Calls';
  static const callsNav = 'How calls start';
  static const account = 'Account';
  static const accountNav = 'Profile picture, username and deleting it';
  static const about = 'About';
  static const aboutNav = 'Version and what the server sees';

  // ---- privacy
  static const requestsTitle = 'Who can start a chat with me';
  static const requestsHelp = 'Chats you already have are not affected.';
  static const requestsEveryone = 'Everyone';
  static const requestsEveryoneHelp = 'Anyone who knows my username can send me a request.';
  static const requestsNobody = 'Nobody';
  static const requestsNobodyHelp = 'New requests from anyone are refused.';
  static const groupsTitle = 'Who can add me to groups';
  static const groupsHelp = 'People I am already in a group with are not affected.';
  static const typingTitle = 'Typing';
  static const typingHelp = 'Controls what people see while you type. Only the drafts I send are affected.';
  static const typingPreview = 'Show as I type';
  static const typingPreviewHelp = 'People see your draft as you type it.';
  static const typingIndicator = 'Show only that I am typing';
  static const typingIndicatorHelp = 'People see that you are typing, not the words.';
  static const typingOff = 'Do not show typing';
  static const typingOffHelp = 'People see nothing while you type. Your messages still arrive when you send them.';
  static const deliveredTitle = 'Send delivered receipts';
  static const deliveredHelp =
      'Others see a mark when I have received their message. When this is off, they see no delivered mark from me.';
  static const readTitle = 'Send read receipts';
  static const readHelp = 'Others see when I have opened their chat. When this is off, they see no read mark from me.';
  static const previewsTitle = 'Link previews';
  static const previewsHelp = 'Adds a card for links I send. The server loads the page to make the card.';
  static const previewsDialogTitle = 'Show link previews?';
  static const previewsDialogBody =
      'When you send a link, your app asks the Yappitron server to load that page, so a preview card '
      '(title, summary, picture) can be added to your message.\n\n'
      '- The server sees the link you preview. It does not see who you send it to, and it stores nothing.\n'
      '- The card is end-to-end encrypted like the rest of the message.\n'
      '- The person you send it to never contacts the website, so the website cannot see their address.\n\n'
      'If you leave this off, links are still tappable and nothing about them reaches the server.';
  static const previewsKeepOff = 'Keep off';
  static const previewsTurnOn = 'Turn on';
  static const blockedTitle = 'Blocked people';
  static const blockedHelp =
      'Blocked people are not told. A request they have sent you is declined. The server knows who has blocked whom; see About.';
  static const blockedNone = 'You have not blocked anyone.';
  static const blockAdd = 'Block someone';
  static const blockPromptTitle = 'Block someone';
  static const blockPromptLabel = 'Their username';
  static const unblock = 'Unblock';
  static const cannotBlockSelf = 'You cannot block yourself.';

  // ---- chats
  static const timerTitle = 'Disappearing messages by default';
  static const timerHelp = 'New chats start with this timer. You can change it in each chat.';
  static const enterSendsTitle = 'Enter sends the message';
  static const enterSendsHelp =
      'On a computer, Enter sends and Shift and Enter starts a new line. When this is off, Enter starts a new line.';
  static const markdownTitle = 'Format Markdown files';
  static const markdownHelp =
      'Shows .md files with headings, lists and links formatted. When this is off, they show as plain text, like a .txt file.';
  static const confirmLinksTitle = 'Ask before opening links';
  static const confirmLinksHelp = 'Shows the full address first, so you can see where a link goes.';
  static const clearAllTitle = 'Clear all local history';
  static const clearAllHelp = 'Removes every message from this device. Your chats stay.';
  static const clearAllConfirmTitle = 'Clear every message on this device?';
  static const clearAllConfirmBody =
      'The messages are removed from this device only. Your other devices and the encrypted history backup keep their copies.';
  static const clearAction = 'Clear';
  static const cleared = 'Messages cleared on this device.';
  static const exportTitle = 'Export my data';
  static const exportHelp =
      'Saves a file with the text, times and senders of the chats on this device. File contents are not included.';
  static const exportNote =
      'Text, times and senders of the chats on this device, with file names and sizes. File contents are not included.';
  static const exportSaved = 'Export saved.';
  static const exportFailed = 'Could not save the export.';

  // ---- media
  static const dlImagesTitle = 'Download photos automatically';
  static const dlImagesHelp =
      'Photos up to 25 MB load on their own. Larger ones, or all of them when this is off, wait for a tap.';
  static const dlVideosTitle = 'Download videos automatically';
  static const dlVideosHelp =
      'Videos load on their own. When this is off, you tap each one to download it. Nothing plays by itself.';
  static const dlVoiceTitle = 'Download voice messages automatically';
  static const dlVoiceHelp = 'Voice messages are ready to play when you open a chat.';
  static const dlFilesTitle = 'Download files automatically';
  static const dlFilesHelp =
      'Files up to this size load on their own, and so do text and Markdown previews. Larger files wait for a tap.';
  static const dlFilesNever = 'Never';
  static String dlFilesUpTo(int mb) => 'Up to $mb MB';
  static const stripTitle = 'Remove location and camera details from photos';
  static const stripHelp = 'Removes location and camera details from the photos I send. Videos are not changed yet.';

  // ---- appearance
  static const themeTitle = 'Theme';
  static const themeHelp = 'Synced to your other devices.';
  static const themeSystem = 'Match my device';
  static const themeLight = 'Light';
  static const themeDark = 'Dark';
  static const textSizeTitle = 'Text size';
  static const textSizeHelp = 'Changes the text size across the app. Your device text size still applies.';
  static const textSizeSample = 'The quick brown fox jumps over the lazy dog.';
  static const reduceMotionTitle = 'Reduce motion';
  static const reduceMotionHelp = 'Turns off sliding and bouncing animations. Fades stay.';

  // ---- security
  static const lockTitle = 'Lock with a PIN';
  static const lockHelp =
      'Asks for a PIN when the app opens, and after the time you choose in the background. '
      'This keeps casual access out on this device. It is not encryption, and it does not replace your device passcode.';
  static const setPin = 'Set a PIN';
  static const changePin = 'Change PIN';
  static const turnOffPin = 'Turn off PIN';
  static const pinDialogTitle = 'Choose a PIN';
  static const pinDialogBody = 'Use 4 to 12 digits. If you forget it, sign out and sign in again.';
  static const pinLabel = 'PIN';
  static const pinConfirmLabel = 'Type it again';
  static const pinMismatch = 'The two PINs do not match.';
  static const pinInvalid = 'Use 4 to 12 digits.';
  static const pinTurnOffTitle = 'Turn off the PIN?';
  static const pinTurnOffBody = 'Enter your current PIN to turn it off.';
  static const pinWrong = 'Wrong PIN.';
  static String pinWait(String wait) => 'Wrong PIN. Wait $wait before you try again.';
  static const lockTimeoutTitle = 'Lock after';
  static const lockTimeoutHelp = 'How long the app can be in the background before it asks for the PIN.';
  static const lockNow = 'Immediately';
  static const lock1 = '1 minute';
  static const lock5 = '5 minutes';
  static const lock15 = '15 minutes';
  static const lockEnterPin = 'Enter your PIN';
  static const unlock = 'Unlock';
  static const lockSignOut = 'Sign out instead';
  static const lockSignOutHelp = 'Removes the PIN from this device and signs you out.';
  static const hideSwitcherTitle = 'Hide chats in the app switcher';
  static const hideSwitcherHelp =
      'On phones, the app shows a blank screen in the app switcher and while it is in the background.';
  static const noCaptureTitle = 'Block screenshots';
  static const noCaptureHelp = 'Stops screenshots and screen recording of Yappitron on this device.';
  static const recoveryTitle = 'Recovery key';
  static const recoveryHelp =
      'The recovery key cannot be shown again. You can make a new one, and the old one stops working at once.';
  static const recoveryAction = 'Make a new recovery key';
  static const recoveryConfirmTitle = 'Make a new recovery key?';
  static const recoveryConfirmBody =
      'The current recovery key stops working. The new one is shown once, so write it down before you close it.';
  static const devicesTitle = 'Linked devices';
  static const devicesHelp = 'See which devices are signed in, and remove the ones you no longer use.';
  static const signOutTitle = 'Sign out on this device';
  static const signOutHelp = 'Your chats stay on this device, encrypted, until you sign in again.';
  static const signOutConfirmTitle = 'Sign out?';
  static const signOutConfirmBody = 'Your chats stay on this device, encrypted. You can sign in again at any time.';
  static const signOutAction = 'Sign out';

  // ---- calls
  static const callCamTitle = 'Start calls with my camera on';
  static const callMicTitle = 'Start calls with my microphone on';
  static const callsHelp = 'Applies to the next call you start or join.';

  // ---- account
  static const profilePictureTitle = 'Profile picture';
  static const profilePictureHelp = 'Shown beside your name in chats and calls.';
  static const profilePicturePrivacy =
      'End-to-end encrypted and shared only with people you chat with. Location and camera details are removed.';
  static const changeProfilePicture = 'Change profile picture';
  static const choosePhoto = 'Choose photo';
  static const takePhoto = 'Take photo';
  static const removePhoto = 'Remove photo';
  static const avatarTooLarge =
      'This image is too large (the limit is 25 MB).';
  static const avatarSaveFailed =
      'Could not save your profile picture. Try another photo or check your connection.';
  static const avatarRemoveFailed =
      'Could not remove your profile picture. Check your connection and try again.';
  static const myLink = 'My link';
  static const myLinkQr = 'QR code for my profile link';
  static const copyLink = 'Copy link';
  static const shareLink = 'Share link';
  static const linkCopied = 'Link copied';
  static const myLinkHelp = 'Share your link so people can find you and send a message request.';
  static const usernameLabel = 'Username';
  static const usernameHelp = 'This is how others find you. It cannot be changed here.';
  static const serverLabel = 'Server';
  static const deleteAccountTitle = 'Delete account';
  static const deleteAccountHelp = 'Removes your account from the server. This cannot be undone.';
  static const deleteSheetTitle = 'Delete your account?';
  static const deleteWhat =
      'Removed from the server: your account and username, your profile picture, your devices and sign-ins, your encrypted history backup, your blocks, your synced settings and the files you sent.';
  static const deleteWhatChats =
      'Everyone in your chats sees that you left. A chat that nobody is in any more is deleted.';
  static const deleteWhatOthers = 'Copies of your messages on other people\'s devices stay on their devices.';
  static const deleteWhatHere = 'This device is cleared as well, and you are signed out.';
  static const deleteWhatNever = 'This cannot be undone.';
  static const deleteTypeLabel = 'Type your username to confirm';
  static const deleteConfirm = 'Delete my account';
  static const accountDeletedNotice = 'Your account was deleted.';

  // ---- about
  static const versionLabel = 'Version';
  static const seesTitle = 'What the server can see';
  static const seesList = [
    'Usernames, and which accounts have started chats with each other.',
    'Whether you set a profile picture and its encrypted size and version, not the picture itself.',
    'Who has blocked whom, and each account\'s privacy choices.',
    'The size and version of your synced settings, but not what they say.',
    'The size of each message and file, and the order messages arrive in.',
    'That a file exists, its size, and who uploaded it. Not its name or contents.',
    'The address of a page, if you turn on link previews, while the preview is made.',
    'Your device push notification token, muted chats and sender-name choice, if you turn on notifications.',
    'Which devices join a voice or video call room and when, not the audio or video itself.',
    'Your network address while you are connected. It is not logged.',
  ];
  static const cannotSeeTitle = 'What the server cannot see';
  static const cannotSeeList = [
    'What you write or type, your files and their names.',
    'Your password. It never leaves your device.',
    'Your email address. Only a keyed hash of it is stored.',
    'When each message was sent, or who sent it. The server stores neither.',
  ];
  static const aboutFooter = 'Messages, live typing and files are encrypted on your device before they are sent.';
  static const diagnosticsTitle = 'Diagnostics';
  static const diagnosticsHelp = 'What went wrong with photos, videos and sending. Kept on this device only.';

  // ---- diagnostics screen
  static const diagnosticsEmpty = 'Nothing has gone wrong here yet.';
  static const diagnosticsIntro =
      'These notes hold no messages, names or file names. Copy them if you report a problem.';
  static const diagnosticsCopy = 'Copy';
  static const diagnosticsClear = 'Clear';
  static const diagnosticsCopied = 'Copied';

  // ---- chat settings sheet
  static const chatSheetTitle = 'Chat settings';
  static const chatSheetHelp =
      'These apply to this chat on this device only. They are not synced to your other devices. '
      'Each one only changes what I send.';
  static const useDefault = 'Use my default';
  static const on = 'On';
  static const off = 'Off';
  static const chatTypingTitle = 'Typing';
  static const chatDeliveredTitle = 'Delivered receipts';
  static const chatReadTitle = 'Read receipts';
  static const chatTimerTitle = 'Disappearing messages';
  static const chatTimerHelp = 'Sets how long new messages in this chat stay.';
  static const chatMuteTitle = 'Mute this chat';
  static const chatMuteHelp = 'New messages do not add to the unread count on this device.';
  static const chatClearTitle = 'Clear this chat on this device';
  static const chatClearHelp = 'Removes the messages in this chat from this device only.';
  static const chatClearConfirmTitle = 'Clear this chat?';
  static const chatClearConfirmBody =
      'The messages are removed from this device only. Your other devices and the encrypted history backup keep their copies.';
  static const chatCleared = 'This chat is cleared on this device.';

  // ---- timer and duration choices
  static const chatTimerNever = 'Messages stay';

  // ---- settings home and profile
  static const profileEncrypted = 'End-to-end encrypted';
  static const dangerGroup = 'Account actions';

  // ---- appearance
  static const lookHeader = 'Look';
  static const motionHeader = 'Motion and feedback';
  static const accentTitle = 'Accent colour';
  static const accentHelp = 'Your bubbles, buttons and the live glow take this colour.';
  static const accentSelected = 'selected';
  static const previewHeader = 'Preview';
  static const previewReceived = 'Are we still on for tonight?';
  static const previewSent = 'Yes. Bring the photos.';
  static const previewTyping = 'Seven at the usual place';
  static const previewSend = 'Send';
  static const hapticsTitle = 'Haptic feedback';
  static const hapticsHelp = 'A short tap when you send, or hold a button. Only on phones that support it.';
  static const soundsTitle = 'Sounds';
  static const soundsHelp = 'Soft sounds when you send and receive';

  // ---- chats and media
  static const defaultsHeader = 'Defaults';
  static const sendingHeader = 'Sending';
  static const historyHeader = 'History';
  static const downloadsHeader = 'Automatic downloads';
  static const photosHeader = 'Photos';
  static const photoQualityTitle = 'Photo quality';
  static const photoQualityHelp =
      'Standard shrinks big photos to about 2560 px. Original keeps every pixel. '
      "Location data is removed when 'Remove location and camera details from photos' is on, which it is by default.";
  static const photoStandard = 'Standard';
  static const photoStandardHelp = 'Smaller files that send faster.';
  static const photoOriginal = 'Original';
  static const photoOriginalHelp = 'Every pixel, so bigger files.';
}
