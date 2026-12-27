// Markdown and text files: a preview in a card with a maximum height that scrolls inside it,
// and a full-screen reader. Inline chat cards decode at most ~16 KB (while the full-screen reader
// decodes up to 200 KB), memoize parsed Markdown style/body across parent rebuilds, reserve a
// consistent placeholder height while loading, and defer auto-load during fast ballistic scrolls.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' show ExtensionSet;
import 'package:material_ui/material_ui.dart';

import '../../state/links.dart';
import '../../state/mime.dart';
import '../../state/models.dart';
import '../strings/media.dart';
import 'chrome.dart';
import 'classify.dart';
import 'file_card.dart';
import 'links.dart';
import 'media_host.dart';

/// Pane height in the chat: a little taller on a wide window.
double previewHeight(double windowWidth) => windowWidth >= 700 ? 420 : 320;

class DocumentCard extends StatefulWidget {
  const DocumentCard({
    super.key,
    required this.host,
    required this.attachment,
    required this.maxWidth,
    required this.markdown,
  });
  final MediaHost host;
  final Attachment attachment;
  final double maxWidth;

  /// Render as Markdown (otherwise monospace text).
  final bool markdown;

  @override
  State<DocumentCard> createState() => _DocumentCardState();
}

class _DocumentCardState extends State<DocumentCard> {
  bool _initialized = false;
  bool _loading = false;
  bool _loaded = false;
  bool _loadFailed = false;
  bool _deferred = false;
  int _loadGen = 0;

  Uint8List? _rawBytes;
  TextPreview? _inlinePreview;
  ValueListenable<bool>? _scrollingNotifier;

  Attachment get a => widget.attachment;
  bool get _autoLoads => a.size <= widget.host.autoLoad.filesMaxBytes;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      _maybeStartAutoLoad();
    }
  }

  @override
  void didUpdateWidget(DocumentCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.id != widget.attachment.id) {
      _detachScrollListener();
      _loadGen++;
      _loading = false;
      _loaded = false;
      _loadFailed = false;
      _deferred = false;
      _rawBytes = null;
      _inlinePreview = null;
      _maybeStartAutoLoad();
    }
  }

  @override
  void dispose() {
    _detachScrollListener();
    super.dispose();
  }

  void _attachScrollListener() {
    final notifier = Scrollable.maybeOf(context)?.position.isScrollingNotifier;
    if (notifier == null || identical(notifier, _scrollingNotifier)) return;
    _detachScrollListener();
    _scrollingNotifier = notifier;
    notifier.addListener(_onScrollChanged);
  }

  void _detachScrollListener() {
    final notifier = _scrollingNotifier;
    if (notifier != null) {
      notifier.removeListener(_onScrollChanged);
      _scrollingNotifier = null;
    }
  }

  void _onScrollChanged() {
    final notifier = _scrollingNotifier;
    if (notifier != null && !notifier.value) {
      _detachScrollListener();
      if (mounted && _deferred && !_loaded && !_loading) {
        _deferred = false;
        _startLoad();
      }
    }
  }

  void _maybeStartAutoLoad() {
    if (!_autoLoads) return;
    final peeked = widget.host.peekBytes(a);
    if (peeked != null) {
      _applyBytes(peeked, notify: false);
      return;
    }
    if (Scrollable.recommendDeferredLoadingForContext(context)) {
      _deferred = true;
      _attachScrollListener();
      return;
    }
    _startLoad(notify: false);
  }

  void _applyBytes(Uint8List bytes, {bool notify = true}) {
    final preview = textPreview(bytes, name: a.name, limit: kInlineDocumentPreviewBytes);
    void assign() {
      _rawBytes = bytes;
      _inlinePreview = preview;
      _loading = false;
      _loaded = true;
      _loadFailed = false;
      _deferred = false;
    }

    if (notify) {
      setState(assign);
    } else {
      assign();
    }
  }

  void _startLoad({bool notify = true}) {
    _detachScrollListener();
    final gen = ++_loadGen;
    final attachment = a;
    if (notify) {
      setState(() {
        _loading = true;
        _deferred = false;
        _loadFailed = false;
      });
    } else {
      _loading = true;
      _deferred = false;
      _loadFailed = false;
    }
    widget.host
        .loadWithCancel(
          attachment,
          isStillNeeded: () => mounted && gen == _loadGen,
        )
        .then(
          (bytes) {
            if (!mounted || gen != _loadGen) return;
            _applyBytes(bytes);
          },
          onError: (_) {
            if (!mounted || gen != _loadGen) return;
            setState(() {
              _loading = false;
              _loaded = true;
              _loadFailed = true;
            });
          },
        );
  }

  void _load() => _startLoad();

  double _loadingHeight(BuildContext context) {
    final max = previewHeight(MediaQuery.sizeOf(context).width);
    return widget.markdown ? max : math.min(max, 120.0);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!_loaded && !_loading && !_deferred) {
      return _frame(
        context,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: TextButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.article_outlined),
              label: Text(MediaStrings.tapToDownload(formatBytes(a.size))),
            ),
          ),
        ),
      );
    }
    if (!_loaded) {
      return _frame(
        context,
        height: _loadingHeight(context),
        child: const Center(
          child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
        scheme: scheme,
      );
    }
    final preview = _inlinePreview;
    if (_loadFailed || preview == null) {
      // Not text after all (or unreadable): show it as a file.
      return FileCard(host: widget.host, attachment: a, width: widget.maxWidth);
    }
    final rawLen = _rawBytes?.length ?? a.size;
    final String? footer;
    if (rawLen > kTextPreviewBytes) {
      footer = MediaStrings.showingFirstPart;
    } else if (preview.truncated) {
      footer = 'Showing preview. Tap Open to read the full file.';
    } else {
      footer = null;
    }
    return _frame(
      context,
      height: _paneHeight(context, preview),
      child: _Scrolling(
        child: DocumentBody(preview: preview, markdown: widget.markdown, confirmLinks: widget.host.confirmLinks),
      ),
      footer: footer,
      onOpen: () => _openReader(context, preview),
      scheme: scheme,
    );
  }

  Widget _frame(
    BuildContext context, {
    required Widget child,
    double? height,
    String? footer,
    VoidCallback? onOpen,
    ColorScheme? scheme,
  }) {
    final s = scheme ?? Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      label: widget.markdown ? MediaStrings.markdownLabel(a.name) : MediaStrings.textLabel(a.name),
      child: SizedBox(
        width: widget.maxWidth,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: s.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(kCardRadius),
            border: Border.all(color: s.outlineVariant),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(kCardRadius),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                  child: Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: s.primary.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(
                          widget.markdown ? Icons.article_outlined : Icons.description_outlined,
                          size: 16,
                          color: s.primary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.labelLarge),
                      ),
                      if (onOpen != null) TextButton(onPressed: onOpen, child: const Text(MediaStrings.open)),
                      IconButton(
                        tooltip: MediaStrings.saveFile,
                        icon: const Icon(Icons.download, size: 20),
                        onPressed: () => widget.host.save(context, a),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: s.outlineVariant),
                if (height != null)
                  SizedBox(
                    height: height,
                    // A full pane fades out at the bottom: the text goes on past the edge.
                    child: _loaded && height >= previewHeight(MediaQuery.sizeOf(context).width)
                        ? _FadeBottom(color: s.surfaceContainerHigh, child: child)
                        : child,
                  )
                else
                  Padding(padding: const EdgeInsets.all(4), child: child),
                if (footer != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                    child: Text(footer, style: text.labelSmall?.copyWith(color: s.onSurfaceVariant)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Plain text does not wrap, so its height is its line count. A short file gets a short card;
  /// Markdown (whose height depends on its layout) gets the full pane.
  double _paneHeight(BuildContext context, TextPreview preview) {
    final max = previewHeight(MediaQuery.sizeOf(context).width);
    if (widget.markdown) return max;
    const lineHeight = 13 * 1.35;
    const padding = 28.0;
    final lines = '\n'.allMatches(preview.text).length + 1;
    return math.min(max, lines * lineHeight + padding);
  }

  void _openReader(BuildContext context, TextPreview fallback) {
    final raw = _rawBytes;
    final full = (raw != null && fallback.truncated)
        ? (textPreview(raw, name: a.name, limit: kTextPreviewBytes) ?? fallback)
        : fallback;
    showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                tooltip: MediaStrings.saveFile,
                icon: const Icon(Icons.download),
                onPressed: () => widget.host.save(context, a),
              ),
              IconButton(
                tooltip: MediaStrings.closeViewer,
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _ReaderBody(preview: full, markdown: widget.markdown, confirmLinks: widget.host.confirmLinks),
                  if (full.truncated)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(MediaStrings.showingFirstPart, style: Theme.of(context).textTheme.labelSmall),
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

/// Fades the bottom edge of [child] into [color], so a pane that is cut off reads as "more below".
/// The fade takes no touches, so the text underneath still scrolls and selects as before.
class _FadeBottom extends StatelessWidget {
  const _FadeBottom({required this.color, required this.child});
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        child,
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 28,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [color.withValues(alpha: 0), color],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The text of a document. Markdown links open through the link confirmation, after a check
/// that they are web addresses. Pictures are never loaded.
class DocumentBody extends StatelessWidget {
  const DocumentBody({super.key, required this.preview, required this.markdown, this.confirmLinks = true});
  final TextPreview preview;
  final bool markdown;
  final bool confirmLinks;

  @override
  Widget build(BuildContext context) {
    if (!markdown) {
      return _PlainText(text: preview.text);
    }
    return _MarkdownText(text: preview.text, confirmLinks: confirmLinks);
  }
}

class _ReaderBody extends StatelessWidget {
  const _ReaderBody({required this.preview, required this.markdown, this.confirmLinks = true});
  final TextPreview preview;
  final bool markdown;
  final bool confirmLinks;

  @override
  Widget build(BuildContext context) =>
      markdown ? _MarkdownText(text: preview.text, confirmLinks: confirmLinks) : _PlainText(text: preview.text);
}

/// Plain text: monospace, selectable, long lines scroll sideways.
class _PlainText extends StatelessWidget {
  const _PlainText({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.all(12),
      // SelectionArea keeps the text selectable and readable by screen readers (a SelectableText
      // shows up as an empty text field to them). No wrapping: long lines scroll sideways.
      child: SelectionArea(
        child: Text(
          text,
          style: TextStyle(
            fontFamily: 'YapMono',
            fontSize: 13,
            height: 1.35,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ),
    );
  }
}

/// Memoizes the [MarkdownStyleSheet] and [MarkdownBody] so unrelated parent rebuilds
/// (typing ticks, timestamps, incoming messages) never re-parse Markdown.
class _MarkdownText extends StatefulWidget {
  const _MarkdownText({required this.text, this.confirmLinks = true});
  final String text;
  final bool confirmLinks;

  @override
  State<_MarkdownText> createState() => _MarkdownTextState();
}

class _MarkdownTextState extends State<_MarkdownText> {
  ColorScheme? _lastScheme;
  TextStyle? _lastBaseStyle;
  MarkdownStyleSheet? _cachedSheet;
  Widget? _cachedBody;

  @override
  void didUpdateWidget(_MarkdownText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text || oldWidget.confirmLinks != widget.confirmLinks) {
      _cachedBody = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final baseStyle = DefaultTextStyle.of(context).style;
    if (_cachedSheet == null || scheme != _lastScheme || baseStyle != _lastBaseStyle) {
      _lastScheme = scheme;
      _lastBaseStyle = baseStyle;
      _cachedSheet = _buildSheet(scheme, baseStyle);
      _cachedBody = null;
    }
    _cachedBody ??= Padding(
      padding: const EdgeInsets.all(12),
      child: MarkdownBody(
        data: widget.text,
        selectable: false,
        extensionSet: ExtensionSet.gitHubWeb,
        styleSheet: _cachedSheet,
        onTapLink: (_, href, _) {
          final url = href == null ? null : validWebLink(href);
          if (url != null) openLink(context, url, confirm: widget.confirmLinks);
        },
        imageBuilder: (uri, title, alt) => _PictureNotLoaded(uri: uri, confirmLinks: widget.confirmLinks),
      ),
    );
    return _cachedBody!;
  }
}

/// Markdown styling from the app's colours. Built from [DefaultTextStyle] rather than the theme
/// object, so it works with the design library the rest of the app uses.
MarkdownStyleSheet _buildSheet(ColorScheme scheme, TextStyle defaultStyle) {
  final base = defaultStyle.copyWith(fontSize: 15, height: 1.45, color: scheme.onSurface);
  TextStyle heading(double size) => base.copyWith(fontSize: size, fontWeight: FontWeight.w700, height: 1.25);
  final code = TextStyle(fontFamily: 'YapMono', fontSize: 13, color: scheme.onSurface);
  return MarkdownStyleSheet(
    p: base,
    pPadding: const EdgeInsets.only(bottom: 6),
    h1: heading(22),
    h2: heading(19),
    h3: heading(17),
    h4: heading(15),
    h5: heading(15),
    h6: heading(14),
    a: TextStyle(color: scheme.primary, decoration: TextDecoration.underline, decorationColor: scheme.primary),
    strong: const TextStyle(fontWeight: FontWeight.w700),
    em: const TextStyle(fontStyle: FontStyle.italic),
    del: const TextStyle(decoration: TextDecoration.lineThrough),
    code: code,
    codeblockPadding: const EdgeInsets.all(10),
    codeblockDecoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
    blockquote: base.copyWith(color: scheme.onSurfaceVariant),
    blockquotePadding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
    blockquoteDecoration: BoxDecoration(
      border: Border(left: BorderSide(color: scheme.outline, width: 3)),
    ),
    listBullet: base,
    tableBorder: TableBorder.all(color: scheme.outlineVariant),
    tableCellsPadding: const EdgeInsets.all(6),
    tableHead: base.copyWith(fontWeight: FontWeight.w700),
    tableBody: base,
  );
}

/// A picture inside a document: shown as a placeholder, never fetched (that would tell the
/// other site who is reading).
class _PictureNotLoaded extends StatelessWidget {
  const _PictureNotLoaded({required this.uri, this.confirmLinks = true});
  final Uri uri;
  final bool confirmLinks;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final host = uri.host.isEmpty ? '' : uri.host;
    final web = validWebLink(uri.toString());
    return Semantics(
      button: web != null,
      label: MediaStrings.pictureFrom(host),
      child: InkWell(
        onTap: web == null ? null : () => openLink(context, web, confirm: confirmLinks),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
          child: Row(
            children: [
              Icon(Icons.image_not_supported_outlined, size: 20, color: scheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  host.isEmpty
                      ? MediaStrings.pictureNotLoaded
                      : '${MediaStrings.pictureFrom(host)}. ${MediaStrings.pictureNotLoaded}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Scrolls its child vertically. A soft fade at the bottom shows that more is below.
class _Scrolling extends StatefulWidget {
  const _Scrolling({required this.child});
  final Widget child;

  @override
  State<_Scrolling> createState() => _ScrollingState();
}

class _ScrollingState extends State<_Scrolling> {
  bool _more = false;
  bool _pendingMore = false;
  bool _scheduled = false;

  void _updateMore(ScrollMetrics m) {
    final more = m.pixels < m.maxScrollExtent - 2;
    if (more == _more && (!_scheduled || more == _pendingMore)) return;
    _pendingMore = more;
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted && _pendingMore != _more) {
        setState(() => _more = _pendingMore);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      children: [
        NotificationListener<Notification>(
          onNotification: (n) {
            // Only observe our own vertical scroll view (depth 0), not inner horizontal text scrolling.
            if (n is ScrollMetricsNotification && n.depth == 0) {
              _updateMore(n.metrics);
            } else if (n is ScrollNotification && n.depth == 0) {
              _updateMore(n.metrics);
            }
            return false;
          },
          child: SingleChildScrollView(child: widget.child),
        ),
        if (_more)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 28,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [scheme.surfaceContainerHigh.withValues(alpha: 0), scheme.surfaceContainerHigh],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
