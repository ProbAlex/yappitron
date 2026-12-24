// Why an attachment could not be loaded. The media widgets show a message for each reason, so a
// person knows whether to try again later (network), whether the file itself is the problem
// (decrypt), or whether it is gone (gone).

import '../api/api_client.dart';

enum AttachmentFailure {
  /// The server could not be reached, or the download failed.
  network,

  /// The bytes did not decrypt with the file's key: the file is damaged or was changed.
  decrypt,

  /// The server no longer has the file.
  gone,
}

class AttachmentException extends ApiException {
  AttachmentException(this.failure, super.status, super.message, {super.cause});

  final AttachmentFailure failure;
}
