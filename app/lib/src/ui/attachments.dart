// Choosing, sending and saving files, and the glue that shows each attachment of a message with
// the widget for its kind (see ui/media/).

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../platform/native_media.dart';
import '../state/app_state.dart';
import '../state/image_size.dart';
import '../state/mime.dart';
import '../state/models.dart';
import '../state/photo_plan.dart';
import 'media/chrome.dart';
import 'media/classify.dart';
import 'media/document_card.dart';
import 'media/file_card.dart';
import 'media/image_tile.dart';
import 'media/media_host.dart';
import 'media/video_card.dart';
import 'strings/media.dart';
import 'strings/chat.dart';
import 'browser_photos.dart';
import 'chat/paste_images.dart';
import 'chat/paste_naming.dart';
import 'theme/theme.dart';

/// Images up to this size are read to find their dimensions when they are chosen.
const _measureImageBytes = 10 * 1024 * 1024;

// ---------------------------------------------------------------- picking

/// What the attach menu offers: photos and videos, GIFs, camera, any file, or clipboard paste.
enum AttachKind { photo, gif, camera, file, paste }

/// What the browser's photo dialog accepts. HEIC and HEIF are listed by name, so iPhone Safari
/// offers the photo library with them. (The conversion to JPEG happens at send time.)
const photoAccept = 'image/*,image/gif,.gif,image/heic,image/heif,.heic,.heif,video/*';

/// What the browser's GIF dialog accepts.
const gifAccept = 'image/gif,.gif,image/webp,.webp';

/// Whether [bytes] represent an animated image (GIF, animated WebP, or APNG) whose frames must
/// not be collapsed by single-frame resize decoding.
bool isAnimatedImageBytes(Uint8List bytes) {
  final format = sniffPhotoFormat(bytes);
  return format == PhotoFormat.gif || photoIsAnimated(bytes, format);
}

final _htmlImgSrcPattern = RegExp(
  r'''<img\b[^>]*?\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)')''',
  caseSensitive: false,
  dotAll: true,
);

final _dataUriImagePattern = RegExp(
  r'^data:image/(gif|png|jpe?g|webp);base64,([A-Za-z0-9+/=\s]+)$',
  caseSensitive: false,
);

/// Extracts strictly inline `data:image/(gif|png|jpe?g|webp);base64,...` images from clipboard HTML.
/// Remote URLs (`http://`, `https://`), SVGs, invalid base64, and 0-byte payloads are ignored.
List<({String mime, Uint8List bytes})> extractDataUriImagesFromHtml(String html) {
  if (html.isEmpty) return const [];
  final lower = html.toLowerCase();
  if (!lower.contains('data:image/')) return const [];

  final results = <({String mime, Uint8List bytes})>[];
  for (final match in _htmlImgSrcPattern.allMatches(html)) {
    final rawSrc = (match.group(1) ?? match.group(2) ?? '').trim();
    if (rawSrc.isEmpty) continue;
    final uriMatch = _dataUriImagePattern.firstMatch(rawSrc);
    if (uriMatch == null) continue;

    final rawSubtype = uriMatch.group(1)!.toLowerCase();
    final subtype = rawSubtype == 'jpg' ? 'jpeg' : rawSubtype;
    final b64 = uriMatch.group(2)!.replaceAll(RegExp(r'\s+'), '');
    if (b64.isEmpty) continue;

    if (results.length >= maxAttachmentsPerMessage) {
      throw ApiException(0, ChatStrings.tooManyAttachments);
    }

    // Reject oversized payloads before allocating decoded bytes.
    final estimatedBytes = (b64.length * 3) ~/ 4;
    if (estimatedBytes > maxAttachmentBytes + 3) {
      throw ApiException(0, ChatStrings.fileTooLarge);
    }

    final Uint8List bytes;
    try {
      bytes = base64Decode(b64);
    } on FormatException {
      continue;
    }
    if (bytes.isEmpty) continue;
    if (bytes.length > maxAttachmentBytes) {
      throw ApiException(0, ChatStrings.fileTooLarge);
    }
    results.add((mime: 'image/$subtype', bytes: bytes));
  }
  return results;
}

/// Extracts strictly same-origin `blob:<origin>/...` image URLs from `<img src="...">` in
/// clipboard HTML. Cross-origin `blob:` URLs, `http:`/`https:`, `javascript:`, and opaque origins
/// are ignored. Capped at [maxAttachmentsPerMessage].
List<String> extractSameOriginBlobUrlsFromHtml(String html, String origin) {
  if (html.isEmpty) return const [];
  final cleanOrigin = origin.trim();
  if (cleanOrigin.isEmpty ||
      cleanOrigin == 'null' ||
      (!cleanOrigin.startsWith('https://') && !cleanOrigin.startsWith('http://'))) {
    return const [];
  }
  final baseOrigin = cleanOrigin.endsWith('/')
      ? cleanOrigin.substring(0, cleanOrigin.length - 1)
      : cleanOrigin;
  final prefix = 'blob:$baseOrigin/';
  if (!html.contains(prefix)) return const [];

  final urls = <String>[];
  for (final match in _htmlImgSrcPattern.allMatches(html)) {
    final rawSrc = (match.group(1) ?? match.group(2) ?? '').trim();
    if (!rawSrc.startsWith(prefix) || rawSrc.length <= prefix.length) continue;
    if (rawSrc.contains(RegExp(r'\s'))) continue;
    urls.add(rawSrc);
    if (urls.length >= maxAttachmentsPerMessage) break;
  }
  return urls;
}

/// Let the person choose files. Returns an empty list if they cancel.
///
/// Must be called straight from the tap that opened the attach menu: the browser only opens a
/// file dialog or reads the clipboard during that gesture, so nothing may be awaited before it.
Future<List<OutgoingFile>> pickOutgoingFiles(AttachKind kind) async {
  if (kind == AttachKind.paste) {
    return readClipboardImages();
  }
  final out = <OutgoingFile>[];
  if (kind == AttachKind.camera && !browserPickSupported) {
    final photo = await ImagePicker().pickImage(source: ImageSource.camera);
    if (photo == null) return out;
    if (await photo.length() > maxAttachmentBytes) throw ApiException(0, ChatStrings.pastedImageTooLarge);
    out.add(await prepareOutgoingFile(photo.name, await photo.readAsBytes()));
    return out;
  }
  if (kind != AttachKind.file && browserPickSupported) {
    final capture = kind == AttachKind.camera;
    final accept = switch (kind) {
      AttachKind.camera => 'image/*',
      AttachKind.gif => gifAccept,
      _ => photoAccept,
    };
    for (final p in await pickPhotosInBrowser(accept: accept, capture: capture)) {
      out.add(await prepareOutgoingFile(p.name, p.bytes, mime: p.mime));
    }
    return out;
  }
  final picked = switch (kind) {
    AttachKind.gif => await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['gif', 'webp'],
      ),
    AttachKind.photo => await FilePicker.pickFiles(type: FileType.media),
    _ => await FilePicker.pickFiles(type: FileType.any),
  };
  for (final f in picked) {
    final length = await f.length() ?? 0;
    if (length > maxAttachmentBytes) {
      throw ApiException(0, '"${f.name}" is too large (the limit is ${maxAttachmentBytes ~/ (1024 * 1024)} MB).');
    }
    out.add(await prepareOutgoingFile(f.name, await f.readAsBytes()));
  }
  return out;
}

Future<OutgoingFile> prepareOutgoingFile(String name, Uint8List bytes, {String? mime}) async {
  if (bytes.length > maxAttachmentBytes) {
    throw ApiException(0, '"$name" is too large (the limit is ${maxAttachmentBytes ~/ (1024 * 1024)} MB).');
  }
  final normalizedMime = (mime ?? '').split(';').first.trim().toLowerCase();
  final resolvedMime = normalizedMime == 'image/jpg' ? 'image/jpeg' : normalizedMime;
  final slash = resolvedMime.indexOf('/');
  final unspecified = resolvedMime.isEmpty ||
      resolvedMime == octetStreamMime ||
      resolvedMime == '*/*' ||
      resolvedMime.endsWith('/*') ||
      slash <= 0 ||
      slash == resolvedMime.length - 1;
  String finalName;
  String finalMime;
  if (unspecified) {
    final info = pastedFileInfo(rawType: mime ?? '', rawName: name, bytes: bytes);
    finalMime = info.mime;
    finalName = info.name;
  } else {
    finalMime = resolvedMime;
    final trimmed = name.trim();
    finalName = trimmed.isNotEmpty ? trimmed : safeNameForMime(finalMime);
  }
  int? w, h;
  if (finalMime.startsWith('image/') && finalMime != 'image/svg+xml' && bytes.length <= _measureImageBytes) {
    final size = await imageSize(bytes);
    w = size?.$1;
    h = size?.$2;
  }
  return OutgoingFile(name: finalName, mime: finalMime, bytes: bytes, width: w, height: h);
}

/// A chosen file, waiting on the message bar: a thumbnail for a picture, the kind's badge for any
/// other file, its name and size, and a button to take it out. [progress] (0 to 1) or [uploading]
/// draws an upload bar along the bottom.
class AttachmentChip extends StatelessWidget {
  const AttachmentChip({
    super.key,
    required this.file,
    this.onRemove,
    this.removeEnabled = true,
    this.progress,
    this.uploading = false,
    this.width = 220,
  });

  final OutgoingFile file;

  /// Takes the file out of the send (null: it stays).
  final VoidCallback? onRemove;

  /// False while a send is in progress, so the chip cannot be taken out mid-send.
  final bool removeEnabled;

  /// Upload progress, 0 to 1, or null when nothing is being sent.
  final double? progress;

  /// Whether the file is being uploaded now (an indeterminate bar when [progress] is null).
  final bool uploading;

  /// Width of the chip in the tray.
  final double width;

  static const double _thumb = 44;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final text = Theme.of(context).textTheme;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final picture = file.mime.startsWith('image/') && file.mime != 'image/svg+xml';
    final animated = picture && isAnimatedImageBytes(file.bytes);
    final badge = FileKindBadge(name: file.name, mime: file.mime, size: _thumb);
    final thumb = picture
        ? ClipRRect(
            borderRadius: BorderRadius.circular(YapRadius.sm),
            child: Image.memory(
              file.bytes,
              width: _thumb,
              height: _thumb,
              fit: BoxFit.cover,
              cacheWidth: animated ? null : (_thumb * dpr).round(),
              errorBuilder: (_, _, _) => badge,
            ),
          )
        : badge;
    final p = progress;
    final busy = uploading || p != null;
    return Container(
      width: width,
      padding: const EdgeInsets.fromLTRB(YapSpace.sm, YapSpace.xs, 0, YapSpace.xs),
      decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(YapRadius.md)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              thumb,
              const SizedBox(width: YapSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.labelLarge),
                    Text(formatBytes(file.bytes.length), maxLines: 1, overflow: TextOverflow.ellipsis, style: text.labelSmall?.copyWith(color: c.textMuted)),
                  ],
                ),
              ),
              if (onRemove != null)
                IconButton(
                  tooltip: MediaStrings.removeAttachmentNamed(file.name),
                  constraints: const BoxConstraints(minWidth: YapSpace.tapTarget, minHeight: YapSpace.tapTarget),
                  padding: EdgeInsets.zero,
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: removeEnabled ? onRemove : null,
                )
              else
                const SizedBox(width: YapSpace.sm),
            ],
          ),
          if (busy)
            Padding(
              padding: const EdgeInsets.fromLTRB(0, YapSpace.xs, YapSpace.sm, YapSpace.xs),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(YapRadius.xs),
                child: LinearProgressIndicator(
                  value: uploading ? null : p?.clamp(0, 1),
                  minHeight: 3,
                  color: c.accent,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- saving

Future<void> saveAttachment(BuildContext context, YapApp app, Attachment a) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final bytes = await app.loadAttachment(a);
    if (!context.mounted) return;
    final mediaKind = classifyAttachment(a.name, a.mime);
    final isGalleryMedia = mediaKind == MediaKind.image ||
        mediaKind == MediaKind.video ||
        a.kind == AttachmentKind.image ||
        a.kind == AttachmentKind.video;
    if (NativeMedia.isSupported && isGalleryMedia) {
      final saved = await NativeMedia.saveToGallery(
        bytes: bytes,
        name: a.name,
        mime: a.mime,
      );
      if (!context.mounted) return;
      final label = defaultTargetPlatform == TargetPlatform.iOS
          ? 'Saved to Photos'
          : 'Saved to gallery';
      (ScaffoldMessenger.maybeOf(context) ?? messenger)?.showSnackBar(
        SnackBar(content: Text(saved ? label : MediaStrings.couldNotSave)),
      );
      return;
    }
    await FilePicker.saveFile(fileName: a.name, bytes: bytes, mimeType: a.mime);
  } on ApiException catch (e) {
    if (!context.mounted) return;
    (ScaffoldMessenger.maybeOf(context) ?? messenger)?.showSnackBar(SnackBar(content: Text(e.message)));
  } catch (_) {
    if (!context.mounted) return;
    (ScaffoldMessenger.maybeOf(context) ?? messenger)?.showSnackBar(
      const SnackBar(content: Text(MediaStrings.couldNotSave)),
    );
  }
}

/// What the media widgets use to load and save attachments of [app].
MediaHost mediaHostFor(YapApp app) => MediaHost(
  load: app.loadAttachment,
  loadTransient: (a) => app.loadAttachment(a, keep: false),
  save: (context, a) => saveAttachment(context, app, a),
  renderMarkdown: app.settings.renderMarkdown,
  confirmLinks: app.settings.confirmLinks,
  autoLoad: app.device.autoLoadRules,
);

// ---------------------------------------------------------------- display

/// All attachments of one message: photos as one image or a grid, then each other file with
/// the widget for its kind. [width] is the width media may take in the chat column.
class AttachmentGroup extends StatelessWidget {
  const AttachmentGroup({
    super.key,
    required this.host,
    required this.attachments,
    required this.width,
    required this.mine,
    this.gallery,
  });
  final MediaHost host;
  final List<Attachment> attachments;
  final double width;

  /// Every picture and video of the chat, for paging in the viewer (null: this message's photos).
  final List<Attachment>? gallery;

  /// Written by this account: the items line up with the right-hand edge of the chat.
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final photos = [
      for (final a in attachments)
        if (classifyAttachment(a.name, a.mime) == MediaKind.image) a,
    ];
    final others = [
      for (final a in attachments)
        if (classifyAttachment(a.name, a.mime) != MediaKind.image) a,
    ];
    // Not stretched: each item keeps its own width (media is capped). Items of a message line up
    // on the message's side, so a narrow photo sits flush with a wide card above or below it.
    return Column(
      crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (photos.isNotEmpty) ImageGroup(host: host, images: photos, maxWidth: width, gallery: gallery),
        for (final a in others) Padding(key: ValueKey(a.id), padding: const EdgeInsets.only(top: 4), child: _one(a)),
      ],
    );
  }

  Widget _one(Attachment a) => switch (classifyAttachment(a.name, a.mime)) {
    MediaKind.video => VideoCard(host: host, attachment: a, maxWidth: width),
    MediaKind.markdown => DocumentCard(host: host, attachment: a, maxWidth: width, markdown: host.renderMarkdown),
    MediaKind.text => DocumentCard(host: host, attachment: a, maxWidth: width, markdown: false),
    MediaKind.image || MediaKind.file => FileCard(host: host, attachment: a, width: width),
  };
}
