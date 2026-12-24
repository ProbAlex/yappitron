// Choosing, sending and saving files, and the glue that shows each attachment of a message with
// the widget for its kind (see ui/media/).

import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../state/image_size.dart';
import '../state/mime.dart';
import '../state/models.dart';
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
import 'theme/theme.dart';

/// Images up to this size are read to find their dimensions when they are chosen.
const _measureImageBytes = 10 * 1024 * 1024;

// ---------------------------------------------------------------- picking

/// What the attach menu offers: photos and videos (the photo library), or any other file.
enum AttachKind { photo, camera, file }

/// What the browser's photo dialog accepts. HEIC and HEIF are listed by name, so iPhone Safari
/// offers the photo library with them. (The conversion to JPEG happens at send time.)
const photoAccept = 'image/*,image/heic,image/heif,.heic,.heif,video/*';

/// Let the person choose files. Returns an empty list if they cancel.
///
/// Must be called straight from the tap that opened the attach menu: the browser only opens a
/// file dialog during that gesture, so nothing may be awaited before the dialog opens.
Future<List<OutgoingFile>> pickOutgoingFiles(AttachKind kind) async {
  final out = <OutgoingFile>[];
  if (kind == AttachKind.camera && !browserPickSupported) {
    final photo = await ImagePicker().pickImage(source: ImageSource.camera);
    if (photo == null) return out;
    if (await photo.length() > maxAttachmentBytes) throw ApiException(0, ChatStrings.pastedImageTooLarge);
    out.add(await prepareOutgoingFile(photo.name, await photo.readAsBytes()));
    return out;
  }
  if (kind != AttachKind.file && browserPickSupported) {
    final camera = kind == AttachKind.camera;
    for (final p in await pickPhotosInBrowser(accept: camera ? 'image/*' : photoAccept, camera: camera)) {
      out.add(await prepareOutgoingFile(p.name, p.bytes));
    }
    return out;
  }
  final picked = await FilePicker.pickFiles(type: kind == AttachKind.photo ? FileType.media : FileType.any);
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
  mime ??= mimeForName(name);
  int? w, h;
  if (mime.startsWith('image/') && mime != 'image/svg+xml' && bytes.length <= _measureImageBytes) {
    final size = await imageSize(bytes);
    w = size?.$1;
    h = size?.$2;
  }
  return OutgoingFile(name: name, mime: mime, bytes: bytes, width: w, height: h);
}

/// Ask for a caption and confirmation before sending [files]. Returns the caption, or null.
///
/// The person can take files out before sending. That changes [files] in place: the caller sends
/// the same list after this returns (see ChatScreen._attach). Sending with nothing left is not
/// possible: the button is off, and the dialog returns null.
Future<String?> confirmSend(BuildContext context, List<OutgoingFile> files, String peer, String initialCaption) {
  final caption = TextEditingController(text: initialCaption);
  return showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialog) => AlertDialog(
        title: Text(ChatStrings.sendTo(peer)),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (files.isEmpty)
                Text(MediaStrings.chooseAtLeastOne)
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: YapSpace.sm,
                      runSpacing: YapSpace.sm,
                      children: [
                        for (final f in files)
                          AttachmentChip(file: f, onRemove: () => setDialog(() => files.remove(f))),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: YapSpace.sm),
              TextField(
                controller: caption,
                decoration: const InputDecoration(labelText: ChatStrings.captionLabel),
                maxLines: 3,
                minLines: 1,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text(ChatStrings.cancel)),
          FilledButton(
            onPressed: files.isEmpty ? null : () => Navigator.pop(context, caption.text),
            child: const Text(ChatStrings.send),
          ),
        ],
      ),
    ),
  );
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
    final badge = FileKindBadge(name: file.name, mime: file.mime, size: _thumb);
    final thumb = picture
        ? ClipRRect(
            borderRadius: BorderRadius.circular(YapRadius.sm),
            child: Image.memory(
              file.bytes,
              width: _thumb,
              height: _thumb,
              fit: BoxFit.cover,
              cacheWidth: (_thumb * dpr).round(),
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
  final messenger = ScaffoldMessenger.of(context);
  try {
    final bytes = await app.loadAttachment(a);
    await FilePicker.saveFile(fileName: a.name, bytes: bytes, mimeType: a.mime);
  } on ApiException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
  } catch (_) {
    messenger.showSnackBar(const SnackBar(content: Text(MediaStrings.couldNotSave)));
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
        for (final a in others) Padding(padding: const EdgeInsets.only(top: 4), child: _one(a)),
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
