import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../../state/mime.dart';
import '../attachments.dart' hide mediaHostFor;
import '../format.dart';
import '../media/classify.dart';
import '../media/image_tile.dart';
import '../media/image_viewer.dart';
import '../media/media_host.dart';
import '../strings/chat.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import '../theme/yap_sheet.dart';
import 'chat_timeline.dart';

List<ChatMessage> _availableMessages(YapApp app, Conversation c) => [
  for (final m in c.messages)
    if (isOrdinary(m) && !m.retracted && !m.expiredAt(DateTime.now()) && !app.isHiddenFromBlocked(m)) m,
];

/// Attachments from the history already decrypted on this device, in chronological order.
List<Attachment> chatGallery(YapApp app, Conversation c) => [
  for (final m in _availableMessages(app, c))
    for (final a in m.attachments)
      if (!a.isVoice && [MediaKind.image, MediaKind.video].contains(classifyAttachment(a.name, a.mime))) a,
];

Future<int?> showChatSearch(BuildContext context, YapApp app, Conversation c) => YapSheet.show<int>(
  context, builder: (_) => _SearchSheet(app: app, conversation: c),
);

class _SearchSheet extends StatefulWidget {
  const _SearchSheet({required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  @override
  State<_SearchSheet> createState() => _SearchSheetState();
}

class _SearchSheetState extends State<_SearchSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final usable = MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom -
        MediaQuery.paddingOf(context).top;
    final maxHeight = math.max(0.0, usable - YapSpace.xxl);
    final height = math.min(maxHeight, (usable * 0.67).clamp(180.0, 560.0));
    return SizedBox(height: height, child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.symmetric(horizontal: YapSpace.lg, vertical: YapSpace.sm), child: TextField(
          autofocus: true,
          decoration: const InputDecoration(labelText: ChatStrings.searchInChat, prefixIcon: Icon(Icons.search)),
          onChanged: (value) => setState(() => _query = value.trim()),
        )),
        Expanded(child: ListenableBuilder(listenable: widget.app.messagesChanges(widget.conversation.id), builder: (context, _) {
          final pattern = _query.isEmpty ? null : RegExp(RegExp.escape(_query), caseSensitive: false);
          final lowerQuery = _query.toLowerCase();
          bool matches(String s) => pattern!.hasMatch(s) || s.toLowerCase().contains(lowerQuery);
          final results = pattern == null
              ? <ChatMessage>[]
              : _availableMessages(widget.app, widget.conversation).reversed.where((m) =>
                  matches(m.text) || matches(m.sender) || m.attachments.any((a) => matches(a.name))).toList();
          if (results.isEmpty) return YapEmptyState(icon: Icons.search, title: _query.isEmpty ? ChatStrings.searchPrompt : ChatStrings.searchEmpty, message: ChatStrings.searchLocal);
          return ListView.builder(itemCount: results.length, itemBuilder: (context, index) {
            final message = results[index];
            final text = message.text.isEmpty ? message.attachments.map((a) => a.name).join(', ') : message.text;
            final match = pattern?.firstMatch(text);
            return ListTile(
              leading: YapAvatar(name: message.sender, size: YapAvatar.small),
              title: Text.rich(TextSpan(children: [
                if (match == null) TextSpan(text: text) else ...[
                  TextSpan(text: text.substring(0, match.start)),
                  TextSpan(text: text.substring(match.start, match.end), style: TextStyle(color: context.yap.onAccentSoft, backgroundColor: context.yap.accentSoft, fontWeight: FontWeight.w600)),
                  TextSpan(text: text.substring(match.end)),
                ],
              ]), maxLines: 3, overflow: TextOverflow.ellipsis),
              subtitle: Text('${message.sender} · ${shortTime(message.time)}', style: theme.textTheme.labelSmall),
              onTap: () => Navigator.pop(context, message.seq),
            );
          });
        })),
      ],
    ));
  }
}

enum _GalleryFilter { all, photos, videos, files, voice }

Future<int?> showSharedMedia(BuildContext context, YapApp app, Conversation c) => YapSheet.show<int>(
  context, builder: (_) => _GallerySheet(app: app, conversation: c),
);

class _GallerySheet extends StatefulWidget {
  const _GallerySheet({required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  @override
  State<_GallerySheet> createState() => _GallerySheetState();
}

class _GallerySheetState extends State<_GallerySheet> {
  _GalleryFilter _filter = _GalleryFilter.all;

  _GalleryFilter _kind(Attachment a) {
    if (a.isVoice) return _GalleryFilter.voice;
    return switch (classifyAttachment(a.name, a.mime)) {
      MediaKind.image => _GalleryFilter.photos,
      MediaKind.video => _GalleryFilter.videos,
      _ => _GalleryFilter.files,
    };
  }

  String _label(_GalleryFilter filter) => switch (filter) {
    _GalleryFilter.all => ChatStrings.galleryAll,
    _GalleryFilter.photos => ChatStrings.galleryPhotos,
    _GalleryFilter.videos => ChatStrings.galleryVideos,
    _GalleryFilter.files => ChatStrings.galleryFiles,
    _GalleryFilter.voice => ChatStrings.galleryVoice,
  };

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final conversation = widget.conversation;
    final host = mediaHostFor(app);
    final usable = MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom -
        MediaQuery.paddingOf(context).top;
    final maxHeight = math.max(0.0, usable - YapSpace.xxl);
    final height = math.min(maxHeight, (usable * 0.72).clamp(240.0, 640.0));
    return SizedBox(height: height, child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.sm, YapSpace.lg, YapSpace.xs), child: Text(ChatStrings.sharedMedia, style: Theme.of(context).textTheme.titleLarge)),
        Padding(padding: const EdgeInsets.symmetric(horizontal: YapSpace.md), child: Wrap(spacing: YapSpace.xs, children: [
          for (final filter in _GalleryFilter.values)
            ChoiceChip(label: Text(_label(filter)), selected: _filter == filter, onSelected: (_) => setState(() => _filter = filter)),
        ])),
        Expanded(child: ListenableBuilder(listenable: app.messagesChanges(conversation.id), builder: (context, _) {
          final items = [for (final m in _availableMessages(app, conversation).reversed) for (final a in m.attachments) if (_filter == _GalleryFilter.all || _kind(a) == _filter) (message: m, attachment: a)];
          if (items.isEmpty) return const YapEmptyState(icon: Icons.photo_library_outlined, title: ChatStrings.sharedMediaEmpty, message: ChatStrings.sharedMediaHelp);
          return GridView.builder(
            padding: const EdgeInsets.all(YapSpace.md),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 150, mainAxisSpacing: YapSpace.sm, crossAxisSpacing: YapSpace.sm),
            itemCount: items.length,
            itemBuilder: (context, index) {
              final item = items[index];
              final a = item.attachment;
              final kind = _kind(a);
              void open() {
                if (kind == _GalleryFilter.photos || kind == _GalleryFilter.videos) {
                  showImageViewer(context, host, [a], 0, gallery: chatGallery(app, conversation));
                } else if (kind == _GalleryFilter.voice) {
                  Navigator.pop(context, item.message.seq);
                } else {
                  saveAttachment(context, app, a);
                }
              }
              if (kind == _GalleryFilter.photos) {
                return LayoutBuilder(
                  key: ValueKey(a.id),
                  builder: (context, size) => ImageTile(
                    key: ValueKey(a.id),
                    host: host,
                    attachment: a,
                    size: Size(size.maxWidth, size.maxHeight),
                    fit: BoxFit.cover,
                    onTap: open,
                  ),
                );
              }
              return Material(
                key: ValueKey(a.id),
                color: context.yap.surfaceRaised,
                borderRadius: BorderRadius.circular(YapRadius.md),
                child: InkWell(
                borderRadius: BorderRadius.circular(YapRadius.md),
                onTap: open,
                child: Padding(padding: const EdgeInsets.all(YapSpace.sm), child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(kind == _GalleryFilter.videos ? Icons.play_circle_outline : kind == _GalleryFilter.voice ? Icons.graphic_eq : Icons.insert_drive_file_outlined, color: context.yap.accent),
                  const SizedBox(height: YapSpace.xs),
                  Flexible(child: Text(a.name, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center)),
                  Text(formatBytes(a.size), style: Theme.of(context).textTheme.labelSmall),
                ])),
              ));
            },
          );
        })),
      ],
    ));
  }
}
