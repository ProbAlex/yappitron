// What the media widgets need from the app: how to get an attachment's decrypted bytes, and how
// to save it. The chat passes the real app; tests pass fakes, so no core is needed to test them.

import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../../state/models.dart';

/// Decrypted bytes of an attachment (downloaded and checked on first use).
typedef BlobLoader = Future<Uint8List> Function(Attachment a);

/// Saves an attachment to the device, through the platform's own save dialog.
typedef BlobSaver = Future<void> Function(BuildContext context, Attachment a);

class MediaHost {
  const MediaHost({required this.load, required this.save});
  final BlobLoader load;
  final BlobSaver save;
}

/// Files over this size are not fetched by themselves: the person taps to load them. Keeps a
/// chat with many large photos from downloading all of them at once.
const kAutoLoadBytes = 10 * 1024 * 1024;

/// Text and markdown are read into memory whole before the preview is cut, so they load by
/// themselves only when small.
const kAutoLoadTextBytes = 1024 * 1024;
