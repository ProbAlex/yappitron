// What the media widgets need from the app: how to get an attachment's decrypted bytes, and how
// to save it. The chat passes the real app; tests pass fakes, so no core is needed to test them.

import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../../state/settings_device.dart';
import '../attachments.dart' show saveAttachment;

/// Decrypted bytes of an attachment (downloaded and checked on first use).
typedef BlobLoader = Future<Uint8List> Function(Attachment a);

/// Synchronous cache probe for decrypted attachment bytes (returns null on cache miss).
typedef BlobPeeker = Uint8List? Function(Attachment a);

/// Cancellable/deferred attachment loader that may skip queued work when [isStillNeeded] is false.
typedef DeferredBlobLoader = Future<Uint8List> Function(
  Attachment a, {
  bool keep,
  bool Function()? isStillNeeded,
});

/// Saves an attachment to the device, through the platform's own save dialog.
typedef BlobSaver = Future<void> Function(BuildContext context, Attachment a);

class MediaHost {
  const MediaHost({
    required this.load,
    required this.save,
    this.loadTransient,
    this.peek,
    this.loadDeferred,
    this.renderMarkdown = true,
    this.confirmLinks = true,
    this.autoLoad = const AutoLoadRules(),
  });
  final BlobLoader load;
  final BlobSaver save;

  /// Loads without keeping the bytes in memory afterwards (large videos). Same as [load] when null.
  final BlobLoader? loadTransient;

  /// Synchronous in-memory cache hit lookup. Null when the caller does not expose a sync cache.
  final BlobPeeker? peek;

  /// Optional deferred/cancellable loader; falls back to [load] / [loadOnce] when null.
  final DeferredBlobLoader? loadDeferred;

  BlobLoader get loadOnce => loadTransient ?? load;

  /// Synchronously returns cached bytes if available, or null.
  Uint8List? peekBytes(Attachment a) => peek?.call(a);

  /// Loads [a], passing [isStillNeeded] through when [loadDeferred] is provided.
  Future<Uint8List> loadWithCancel(
    Attachment a, {
    bool keep = true,
    bool Function()? isStillNeeded,
  }) {
    final deferred = loadDeferred;
    if (deferred != null) {
      return deferred(a, keep: keep, isStillNeeded: isStillNeeded);
    }
    return keep ? load(a) : loadOnce(a);
  }

  /// Show Markdown files as formatted text (off: as plain text, like a .txt file).
  final bool renderMarkdown;

  /// Ask before a link opens (off: a tapped link opens at once).
  final bool confirmLinks;

  /// Which files load by themselves (see [AutoLoadRules]).
  final AutoLoadRules autoLoad;
}

final _hosts = Expando<MediaHost>('mediaHost');

/// Cached [MediaHost] per [YapApp] so message rows reuse one host with zero allocations while
/// still refreshing if markdown, link confirmation, or auto-load rules change.
MediaHost mediaHostFor(YapApp app) {
  final renderMarkdown = app.settings.renderMarkdown;
  final confirmLinks = app.settings.confirmLinks;
  final autoLoad = app.device.autoLoadRules;
  final cached = _hosts[app];
  if (cached != null &&
      cached.renderMarkdown == renderMarkdown &&
      cached.confirmLinks == confirmLinks &&
      cached.autoLoad.images == autoLoad.images &&
      cached.autoLoad.videos == autoLoad.videos &&
      cached.autoLoad.voice == autoLoad.voice &&
      cached.autoLoad.filesMaxBytes == autoLoad.filesMaxBytes) {
    return cached;
  }
  final host = MediaHost(
    load: app.loadAttachment,
    loadTransient: (a) => app.loadAttachment(a, keep: false),
    peek: (a) => app.cachedAttachmentBytes(a.id),
    loadDeferred: (a, {bool keep = true, bool Function()? isStillNeeded}) =>
        app.loadAttachment(a, keep: keep, isStillNeeded: isStillNeeded),
    save: (context, a) => saveAttachment(context, app, a),
    renderMarkdown: renderMarkdown,
    confirmLinks: confirmLinks,
    autoLoad: autoLoad,
  );
  _hosts[app] = host;
  return host;
}
