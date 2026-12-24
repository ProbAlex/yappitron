// The words and the diagnostic code for a photo that could not be loaded. Shared by the photo
// frame and the full-screen viewer, so both say the same thing.

import '../../state/attachment_failure.dart';
import '../strings/media.dart';

String photoLoadMessage(Object e) => switch (e) {
  AttachmentException(failure: AttachmentFailure.network) => MediaStrings.photoNetworkError,
  AttachmentException(failure: AttachmentFailure.decrypt) => MediaStrings.photoCouldNotDecrypt,
  AttachmentException(failure: AttachmentFailure.gone) => MediaStrings.photoGone,
  _ => MediaStrings.couldNotLoadPhoto,
};

/// A short code for the Diagnostics screen (never the message's content or the file).
String photoLoadCode(Object e) => switch (e) {
  AttachmentException(failure: AttachmentFailure.network) => 'photo.load.network',
  AttachmentException(failure: AttachmentFailure.decrypt) => 'photo.load.decrypt',
  AttachmentException(failure: AttachmentFailure.gone) => 'photo.load.gone',
  _ => 'photo.load.failed',
};
