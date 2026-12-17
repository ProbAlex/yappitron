// Choosing, sending and saving files, and the glue that shows each attachment of a message with
// the widget for its kind (see ui/media/).

import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../state/image_size.dart';
import '../state/mime.dart';
import '../state/models.dart';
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
enum AttachKind { photo, file }

/// What the browser's photo dialog accepts. HEIC and HEIF are listed by name, so iPhone Safari
/// offers the photo library with them. (The conversion to JPEG happens at send time.)
const photoAccept = 'image/*,image/heic,image/heif,.heic,.heif,video/*';

/// Let the person choose files. Returns an empty list if they cancel.
///
/// Must be called straight from the tap that opened the attach menu: the browser only opens a
/// file dialog during that gesture, so nothing may be awaited before the dialog opens.
Future<List<OutgoingFile>> pickOutgoingFiles(AttachKind kind) async {
  final out = <OutgoingFile>[];
  if (kind == AttachKind.photo && browserPickSupported) {
    for (final p in await pickPhotosInBrowser(accept: photoAccept)) {
      out.add(await _outgoing(p.name, p.bytes));
    }
    return out;
  }
  final picked = await FilePicker.pickFiles(type: kind == AttachKind.photo ? FileType.media : FileType.any);
  for (final f in picked) {
    final length = await f.length() ?? 0;
    if (length > maxAttachmentBytes) {
      throw ApiException(0, '"${f.name}" is too large (the limit is ${maxAttachmentBytes ~/ (1024 * 1024)} MB).');
    }
    out.add(await _outgoing(f.name, await f.readAsBytes()));
  }
  return out;
}

Future<OutgoingFile> _outgoing(String name, Uint8List bytes) async {
  if (bytes.length > maxAttachmentBytes) {
    throw ApiException(0, '"$name" is too large (the limit is ${maxAttachmentBytes ~/ (1024 * 1024)} MB).');
  }
  final mime = mimeForName(name);
  int? w, h;
  if (mime.startsWith('image/') && mime != 'image/svg+xml' && bytes.length <= _measureImageBytes) {
    final size = await imageSize(bytes);
    w = size?.$1;
    h = size?.$2;
  }
  return OutgoingFile(name: name, mime: mime, bytes: bytes, width: w, height: h);
}

/// Ask for a caption and confirmation before sending [files]. Returns the caption, or null.
Future<String?> confirmSend(BuildContext context, List<OutgoingFile> files, String peer, String initialCaption) {
  final caption = TextEditingController(text: initialCaption);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(ChatStrings.sendTo(peer)),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final f in files.take(6))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(fileIcon(f.name, f.mime)),
                title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(formatBytes(f.bytes.length)),
              ),
            if (files.length > 6) Text(ChatStrings.moreFiles(files.length - 6)),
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
        FilledButton(onPressed: () => Navigator.pop(context, caption.text), child: const Text(ChatStrings.send)),
      ],
    ),
  );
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
  });
  final MediaHost host;
  final List<Attachment> attachments;
  final double width;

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
        if (photos.isNotEmpty) ImageGroup(host: host, images: photos, maxWidth: width),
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
