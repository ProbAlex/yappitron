// What the media widgets need from the app: how to get an attachment's decrypted bytes, and how
// to save it. The chat passes the real app; tests pass fakes, so no core is needed to test them.

import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../../state/models.dart';
import '../../state/settings_device.dart';

/// Decrypted bytes of an attachment (downloaded and checked on first use).
typedef BlobLoader = Future<Uint8List> Function(Attachment a);

/// Saves an attachment to the device, through the platform's own save dialog.
typedef BlobSaver = Future<void> Function(BuildContext context, Attachment a);

class MediaHost {
  const MediaHost({
    required this.load,
    required this.save,
    this.loadTransient,
    this.renderMarkdown = true,
    this.confirmLinks = true,
    this.autoLoad = const AutoLoadRules(),
  });
  final BlobLoader load;
  final BlobSaver save;

  /// Loads without keeping the bytes in memory afterwards (large videos). Same as [load] when null.
  final BlobLoader? loadTransient;

  BlobLoader get loadOnce => loadTransient ?? load;

  /// Show Markdown files as formatted text (off: as plain text, like a .txt file).
  final bool renderMarkdown;

  /// Ask before a link opens (off: a tapped link opens at once).
  final bool confirmLinks;

  /// Which files load by themselves (see [AutoLoadRules]).
  final AutoLoadRules autoLoad;
}
