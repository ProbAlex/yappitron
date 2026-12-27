// Every user-visible string of the media widgets: photos, videos, files, links and previews.
// Plain, short, warm. Keep it that way when editing.

import 'package:flutter/foundation.dart' show kIsWeb;

abstract final class MediaStrings {
  // Photos
  static String photoLabel(String name) => 'Photo $name';

  /// The card that stands in for a file that does not load by itself (see AutoLoadRules).
  static String tapToDownload(String size) => 'Tap to download ($size)';
  static const couldNotLoadPhoto = 'Could not load this photo';
  static const photoNetworkError = 'Could not download this photo. Check your connection and try again.';
  static const photoCouldNotDecrypt = 'This photo could not be decrypted. The file may be damaged.';
  static const photoGone = 'This photo is no longer on the server.';
  static const photoFormatNotShown = "This photo format can't be shown here. Save it to open it on your device.";
  static const photoCannotSend =
      "This photo format can't be sent from this browser. Try taking a screenshot of it or choosing a different photo.";
  static const photoCannotSendHere =
      "This photo format can't be sent from this device. Try a JPEG or PNG photo instead.";
  static const photoDamaged = 'This photo could not be read. It may be damaged.';
  static const tryAgain = 'Try again';
  static const closeViewer = 'Close';
  static const savePhoto = 'Save';
  static const previousPhoto = 'Previous photo';
  static const nextPhoto = 'Next photo';
  static String photoCount(int shown, int total) => '$shown of $total';

  // Links
  static String linkPreview(String title) => 'Link preview: $title';
  static String openLinkTitle(String host) => 'Open $host?';
  static const openLinkBody = 'This link goes to:';
  static const cancel = 'Cancel';
  static String openHost(String host) => 'Open $host';
  static const linkCopied = 'Link copied';
  static const copyLinkHint = 'Long press to copy the link';
  static String buildingPreview(String host) => 'Building a preview of $host';
  static const sendWithoutPreview = 'Send without a preview';
  static const pictureNotLoaded = 'Pictures from other sites are not loaded here, to keep your address private.';
  static String pictureFrom(String host) => 'Picture from $host';

  // Videos
  static String videoLabel(String name) => 'Video $name';
  static const playVideo = 'Play';
  static const pauseVideo = 'Pause';
  static const mute = 'Mute';
  static const unmute = 'Unmute';
  static const fullScreen = 'Full screen';
  static const exitFullScreen = 'Exit full screen';
  static const seekVideo = 'Position';
  static const videoCouldNotPlay = 'This video could not be played here. You can save it and open it on your device.';
  static const videoOpensOutside = 'Opens in your video player';
  static const videoOpened = 'Opened in your video player';
  static String videoDownloading(String size) => 'Downloading $size...';
  static const videoNetworkError = 'Could not download this video. Check your connection and try again.';
  static const videoCouldNotDecrypt = 'This video could not be decrypted. The file may be damaged.';
  static const videoGone = 'This video is no longer on the server.';
  static const videoTooLarge = kIsWeb
      ? 'This video is too large to open in the browser. Save it to open it on your device.'
      : 'This video is too large to open here. Save it to open it on your device.';
  static const saveVideo = 'Save';

  // Text and markdown
  static String textLabel(String name) => 'Text file $name';
  static String markdownLabel(String name) => 'Markdown document $name';
  static const showingFirstPart = 'Showing the first 200 KB. Save the file to see all of it.';
  static const open = 'Open';

  // Viewer
  static const photoDetails = 'Details';
  static const hidePhotoDetails = 'Hide details';
  static const copyImage = 'Copy';
  static const imageCopied = 'Image copied';
  static const imageCopyFailed = 'Could not copy this image';
  static String photoSize(int w, int h) => '$w × $h';

  // Attaching
  static const attachPhotoOrVideo = 'Photo or video';
  static const attachGif = 'GIF';
  static const attachFile = 'File';
  static const attachCamera = 'Camera';
  static const attachPasteFromClipboard = 'Paste from clipboard';
  static const clipboardPermissionDenied = 'Clipboard access was blocked by the browser.';
  static const clipboardNoImage = 'No image or GIF found on the clipboard.';
  static const removeAttachment = 'Remove';
  static String removeAttachmentNamed(String name) => 'Remove $name';

  // Files
  static String fileLabel(String name, String size) => 'File $name, $size. Save';
  static String attachmentLabel(String name, String size) => '$name, $size';
  static String fileDownloading(String size) => 'Downloading $size…';
  static const saveFile = 'Save file';
  static const couldNotSave = 'Could not save the file';
}
