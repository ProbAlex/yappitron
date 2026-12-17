// Links in messages: tappable text with the domain emphasised, link cards with a picture, the
// confirmation before any link opens, and the chip shown while a preview is being built.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../state/links.dart';
import '../../state/models.dart';
import '../strings/media.dart';
import '../theme/theme.dart';
import 'image_tile.dart';
import 'layout.dart';
import 'media_host.dart';

/// Open a link the person tapped, after showing where it really goes. Links in messages can
/// come from strangers, and the visible text of a link is not always its destination.
/// How a link is opened. Replaced in tests; the default hands it to the platform.
Future<bool> Function(Uri url) launchExternal = (url) => launchUrl(url, mode: LaunchMode.externalApplication);

/// Open a link. With [confirm] (the default) the confirmation shows where it really goes first.
/// Anything that is not a web address (http or https) never opens.
Future<void> openLink(BuildContext context, Uri url, {bool confirm = true}) async {
  if (url.scheme != 'http' && url.scheme != 'https') return;
  if (!confirm) {
    await launchExternal(url);
    return;
  }
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(MediaStrings.openLinkTitle(url.host)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(MediaStrings.openLinkBody),
          const SizedBox(height: 6),
          SelectableText(url.toString(), style: const TextStyle(fontFamily: 'YapMono')),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text(MediaStrings.cancel)),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(MediaStrings.openHost(url.host))),
      ],
    ),
  );
  if (go == true) await launchExternal(url);
}

/// Message text with its links made tappable. The domain of each link is bold, so a long path
/// does not hide where it goes.
class LinkText extends StatefulWidget {
  const LinkText(this.text, {super.key, this.confirmLinks = true, this.onAccent = false});
  final String text;

  /// On one of my own bubbles (deep accent): links take the bubble's text colour, underlined.
  final bool onAccent;

  /// Off: a tapped link opens without the confirmation.
  final bool confirmLinks;

  @override
  State<LinkText> createState() => _LinkTextState();
}

class _LinkTextState extends State<LinkText> {
  final _recognizers = <TapGestureRecognizer>[];

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final parts = splitLinks(widget.text);
    if (parts.every((p) => !p.isLink)) return SelectableText(widget.text);
    final linkColor = widget.onAccent ? context.yap.onBubbleMine : Theme.of(context).colorScheme.primary;
    final linkStyle = TextStyle(color: linkColor, decoration: TextDecoration.underline, decorationColor: linkColor);
    return SelectableText.rich(
      TextSpan(
        children: [
          for (final p in parts)
            if (p.url == null) TextSpan(text: p.text) else _linkSpan(p, linkStyle),
        ],
      ),
    );
  }

  TextSpan _linkSpan(TextPart p, TextStyle style) {
    final url = p.url!;
    final recognizer = TapGestureRecognizer()..onTap = () => openLink(context, url, confirm: widget.confirmLinks);
    _recognizers.add(recognizer);
    final at = p.text.toLowerCase().indexOf(url.host.toLowerCase());
    if (at < 0) {
      return TextSpan(text: p.text, style: style, recognizer: recognizer);
    }
    final end = at + url.host.length;
    return TextSpan(
      style: style,
      recognizer: recognizer,
      children: [
        if (at > 0) TextSpan(text: p.text.substring(0, at)),
        TextSpan(
          text: p.text.substring(at, end),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        if (end < p.text.length) TextSpan(text: p.text.substring(end)),
      ],
    );
  }
}

/// A card under a message summarising a link, with its picture on top. Built by the sender.
/// Tap opens the link (after asking); long press copies it.
class LinkCard extends StatelessWidget {
  const LinkCard({super.key, required this.host, required this.preview, required this.width});
  final MediaHost host;
  final LinkPreview preview;

  /// Width of the card (the same width media take in the column).
  final double width;

  @override
  Widget build(BuildContext context) {
    final p = preview;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final uri = validWebLink(p.url);
    final site = p.site ?? uri?.host ?? '';
    final imageSize = Size(width, width / kLinkImageRatio);
    return Semantics(
      container: true,
      link: uri != null,
      label: MediaStrings.linkPreview(p.title ?? site),
      hint: MediaStrings.copyLinkHint,
      child: SizedBox(
        width: width,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              onTap: uri == null ? null : () => openLink(context, uri, confirm: host.confirmLinks),
              onLongPress: () {
                Clipboard.setData(ClipboardData(text: p.url));
                ScaffoldMessenger.maybeOf(context)
                    ?.showSnackBar(const SnackBar(content: Text(MediaStrings.linkCopied)));
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // The picture is decoration here: the card's own label says what it is.
                  if (p.image != null)
                    ExcludeSemantics(
                      child: ImageTile(host: host, attachment: p.image!, size: imageSize, radius: 0, fit: BoxFit.cover),
                    )
                  else
                    ExcludeSemantics(
                      child: SizedBox(
                        width: imageSize.width,
                        height: imageSize.height,
                        child: ColoredBox(
                          color: scheme.surfaceContainerHighest,
                          child: Icon(Icons.link, size: 32, color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.public, size: 14, color: scheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                site,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ),
                          ],
                        ),
                        if (p.title != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              p.title!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                        if (p.description != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              p.description!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shown above the composer while a link preview is being fetched. Its button sends the message
/// without the card.
class PreviewBuildingChip extends StatelessWidget {
  const PreviewBuildingChip({super.key, required this.pending});
  final PendingPreview pending;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final host = validWebLink(pending.url)?.host ?? pending.url;
    return Semantics(
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          children: [
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                MediaStrings.buildingPreview(host),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            IconButton(
              tooltip: MediaStrings.sendWithoutPreview,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 18),
              onPressed: pending.skip,
            ),
          ],
        ),
      ),
    );
  }
}
