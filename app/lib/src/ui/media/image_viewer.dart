// Full-screen viewer on an ink background: pinch and double-tap zoom, swipe or arrows to turn the
// page, swipe down to close, a glass bar with Save, Copy, details and Close. Pages go through the
// photos of the message, or through every picture and video of the chat when the caller gives a
// [gallery]. Zoomed in, swiping pans the photo instead of turning the page.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/diagnostics.dart';
import '../../state/mime.dart';
import '../../state/models.dart';
import '../../state/photo_plan.dart';
import '../strings/media.dart';
import '../theme/theme.dart';
import 'chrome.dart';
import 'classify.dart';
import 'image_copy.dart';
import 'layout.dart';
import 'media_host.dart';
import 'photo_errors.dart';
import 'photo_html.dart';
import 'video_card.dart';

const _doubleTapZoom = 2.5;
const _maxZoom = 5.0;

/// Sensible maximum decode edge for static photos in the full-screen viewer.
const _kMaxViewerDecodePx = 2400;

/// How far down a page must be dragged to close the viewer, in dp (or a fast flick).
const _dismissDistance = 120.0;
const _dismissFlick = 900.0;

/// Opens the viewer on [images][index]. Without [gallery] it pages through [images]. With it, the
/// viewer pages through every picture and video of the chat, starting at the same attachment.
Future<void> showImageViewer(
  BuildContext context,
  MediaHost host,
  List<Attachment> images,
  int index, {
  List<Attachment>? gallery,
}) {
  var items = [
    for (final a in gallery ?? images)
      if (_viewable(a)) a,
  ];
  var start = items.indexWhere((a) => a.id == images[index].id);
  if (start < 0) {
    items = images;
    start = index;
  }
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog.fullscreen(
      backgroundColor: Colors.transparent,
      child: _ImageViewer(host: host, items: items, index: start),
    ),
  );
}

bool _viewable(Attachment a) {
  final kind = classifyAttachment(a.name, a.mime);
  return kind == MediaKind.image || kind == MediaKind.video;
}

class _ImageViewer extends StatefulWidget {
  const _ImageViewer({required this.host, required this.items, required this.index});
  final MediaHost host;
  final List<Attachment> items;
  final int index;

  @override
  State<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<_ImageViewer> {
  late final PageController _pages = PageController(initialPage: widget.index);
  late TransformationController _zoom = _newZoom();
  late int _page = widget.index;
  bool _zoomed = false;
  final _focus = FocusNode();
  final _loads = <int, Future<Uint8List>>{};
  Offset _lastTap = Offset.zero;

  /// Vertical drag (swipe down to close). Zero at rest.
  double _dragY = 0;
  bool _dragging = false;
  bool _details = false;
  String? _notice;
  Timer? _noticeTimer;

  Attachment get _current => widget.items[_page];
  bool get _isImage => classifyAttachment(_current.name, _current.mime) == MediaKind.image;

  TransformationController _newZoom() => TransformationController()..addListener(_onZoomChanged);

  void _evictDistantLoads(int centerPage) {
    _loads.removeWhere((i, _) => (i - centerPage).abs() > 1);
  }

  /// Loaded once per visible page (with ±1 neighbor window; distant pages evicted on swipe).
  Future<Uint8List> _loadFor(int i) {
    _evictDistantLoads(_page);
    return _loads.putIfAbsent(i, () => widget.host.load(widget.items[i]));
  }

  @override
  void dispose() {
    _noticeTimer?.cancel();
    _zoom.removeListener(_onZoomChanged);
    _zoom.dispose();
    _pages.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onZoomChanged() {
    final zoomed = _zoom.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed || (zoomed && (_dragY != 0 || _dragging))) {
      setState(() {
        _zoomed = zoomed;
        if (zoomed) {
          _dragY = 0;
          _dragging = false;
        }
      });
    }
  }

  void _turn(int to) {
    if (to < 0 || to >= widget.items.length) return;
    _pages.animateToPage(
      to,
      duration: YapMotion.duration(context, const Duration(milliseconds: 220)),
      curve: Curves.easeOut,
    );
  }

  void _doubleTap(TransformationController c) {
    if (c.value.getMaxScaleOnAxis() > 1.01) {
      c.value = Matrix4.identity();
    } else {
      // Zoom in around the point that was tapped.
      final at = _lastTap;
      c.value = Matrix4.identity()
        ..translateByDouble(at.dx * (1 - _doubleTapZoom), at.dy * (1 - _doubleTapZoom), 0, 1)
        ..scaleByDouble(_doubleTapZoom, _doubleTapZoom, 1, 1);
    }
  }

  void _dragUpdate(DragUpdateDetails d) {
    _dragging = true;
    setState(() => _dragY = math.max(0, _dragY + d.delta.dy));
  }

  void _dragEnd(DragEndDetails d) {
    if (_dragY > _dismissDistance || d.velocity.pixelsPerSecond.dy > _dismissFlick) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _dragY = 0;
      _dragging = false;
    });
  }

  void _dragCancel() {
    if (_dragY != 0 || _dragging) {
      setState(() {
        _dragY = 0;
        _dragging = false;
      });
    }
  }

  void _say(String text) {
    _noticeTimer?.cancel();
    setState(() => _notice = text);
    _noticeTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  Future<void> _copy() async {
    final a = _current;
    var ok = false;
    try {
      ok = await copyImage(await _loadFor(_page), a.mime);
    } catch (_) {
      ok = false;
    }
    if (mounted) {
      _say(ok ? MediaStrings.imageCopied : MediaStrings.imageCopyFailed);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.pop(context);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _turn(_page - 1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _turn(_page + 1);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.items.length;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    // Decoded up to twice the screen size, capped sensibly so tall screenshots don't blow GPU RAM.
    final decodeWidth = math.max(1, math.min(_kMaxViewerDecodePx, (size.width * dpr * 2).round()));
    final decodeHeight = math.max(1, math.min(_kMaxViewerDecodePx, (size.height * dpr * 2).round()));
    final a = _current;
    final wide = size.width >= 700;
    final canCopy = _isImage && imageCopySupported;
    final ink = YapColors.dark.text;

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Stack(
        children: [
          // The ink fades as the page is dragged down, so the chat shows through a little.
          Positioned.fill(
            child: ColoredBox(color: inkColor.withValues(alpha: 1 - math.min(_dragY / 400, 0.6))),
          ),
          AnimatedSlide(
            offset: Offset(0, _dragY / size.height),
            duration: _dragging ? Duration.zero : YapMotion.duration(context, YapMotion.medium),
            curve: YapMotion.enter,
            child: GestureDetector(
              onVerticalDragUpdate: _zoomed ? null : _dragUpdate,
              onVerticalDragEnd: _zoomed ? null : _dragEnd,
              onVerticalDragCancel: _zoomed ? null : _dragCancel,
              child: PageView.builder(
                controller: _pages,
                physics: _zoomed ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
                itemCount: count,
                onPageChanged: (i) {
                  final prev = _zoom;
                  prev.removeListener(_onZoomChanged);
                  prev.dispose();
                  _zoom = _newZoom();
                  _evictDistantLoads(i);
                  setState(() {
                    _page = i;
                    _zoomed = false;
                    _dragY = 0;
                    _dragging = false;
                    _details = false;
                  });
                },
                itemBuilder: (context, i) {
                  final item = widget.items[i];
                  if (classifyAttachment(item.name, item.mime) == MediaKind.video) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: VideoCard(
                          host: widget.host,
                          attachment: item,
                          maxWidth: math.min(size.width - 32, kMaxMediaWidth),
                        ),
                      ),
                    );
                  }
                  final active = i == _page;
                  final zoom = active ? _zoom : null;
                  return _Page(
                    bytes: _loadFor(i),
                    decodeWidth: decodeWidth,
                    decodeHeight: decodeHeight,
                    zoom: zoom,
                    zoomed: active && _zoomed,
                    onTapDown: (at) => _lastTap = at,
                    onDoubleTap: zoom == null ? null : () => _doubleTap(zoom),
                    label: MediaStrings.photoLabel(item.name),
                  );
                },
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: InkGlass(
                borderRadius: BorderRadius.zero,
                opacity: 0.6,
                padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                child: Row(
                  children: [
                    if (count > 1)
                      Text(
                        MediaStrings.photoCount(_page + 1, count),
                        style: TextStyle(color: ink, fontWeight: FontWeight.w600),
                      ),
                    const Spacer(),
                    IconButton(
                      tooltip: _details ? MediaStrings.hidePhotoDetails : MediaStrings.photoDetails,
                      color: ink,
                      icon: Icon(_details ? Icons.info : Icons.info_outline),
                      onPressed: () => setState(() => _details = !_details),
                    ),
                    if (canCopy)
                      IconButton(
                        tooltip: MediaStrings.copyImage,
                        color: ink,
                        icon: const Icon(Icons.copy_outlined),
                        onPressed: _copy,
                      ),
                    IconButton(
                      tooltip: MediaStrings.savePhoto,
                      color: ink,
                      icon: const Icon(Icons.download),
                      onPressed: () => widget.host.save(context, a),
                    ),
                    IconButton(
                      tooltip: MediaStrings.closeViewer,
                      color: ink,
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_details || _notice != null)
            Positioned(
              top: 64 + padding.top,
              left: 12,
              right: 12,
              child: Align(
                alignment: Alignment.centerLeft,
                child: MediaChip(label: _notice ?? _detailsLine(a), icon: _notice == null ? Icons.info_outline : null),
              ),
            ),
          if (wide && count > 1 && _page > 0)
            Positioned(
              left: padding.left + YapSpace.sm,
              top: 0,
              bottom: 0,
              child: Center(
                child: IconButton.filled(
                  tooltip: MediaStrings.previousPhoto,
                  icon: const Icon(Icons.chevron_left),
                  onPressed: () => _turn(_page - 1),
                ),
              ),
            ),
          if (wide && count > 1 && _page < count - 1)
            Positioned(
              right: padding.right + YapSpace.sm,
              top: 0,
              bottom: 0,
              child: Center(
                child: IconButton.filled(
                  tooltip: MediaStrings.nextPhoto,
                  icon: const Icon(Icons.chevron_right),
                  onPressed: () => _turn(_page + 1),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// "photo.jpg · 2.1 MB · 4032 × 3024", the parts that are known.
String _detailsLine(Attachment a) {
  final parts = [
    a.name,
    formatBytes(a.size),
    if (a.width != null && a.height != null && a.width! > 0 && a.height! > 0)
      MediaStrings.photoSize(a.width!, a.height!),
  ];
  return parts.join(' · ');
}

class _Page extends StatelessWidget {
  const _Page({
    required this.bytes,
    required this.decodeWidth,
    required this.decodeHeight,
    required this.zoom,
    required this.zoomed,
    required this.onTapDown,
    required this.onDoubleTap,
    required this.label,
  });
  final Future<Uint8List> bytes;
  final int decodeWidth;
  final int decodeHeight;
  final TransformationController? zoom;
  final bool zoomed;
  final ValueChanged<Offset> onTapDown;
  final VoidCallback? onDoubleTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    final ink = YapColors.dark.text;
    return FutureBuilder<Uint8List>(
      future: bytes,
      builder: (context, snap) {
        final data = snap.data;
        if (data == null) {
          if (snap.hasError) {
            diagnostics.record('photo', photoLoadCode(snap.error!), 'A photo could not be loaded');
            return Center(
              child: Text(
                photoLoadMessage(snap.error!),
                textAlign: TextAlign.center,
                style: TextStyle(color: ink),
              ),
            );
          }
          return Center(
            child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2, color: ink)),
          );
        }
        final format = sniffPhotoFormat(data);
        final animated = format == PhotoFormat.gif || photoIsAnimated(data, format);
        final ImageProvider imageProvider = animated
            ? MemoryImage(data)
            : ResizeImage(
                MemoryImage(data),
                width: decodeWidth,
                height: decodeHeight,
                policy: ResizeImagePolicy.fit,
              );
        final picture = Center(
          child: Semantics(
            image: true,
            label: label,
            child: Image(
              image: imageProvider,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              // The browser's own image element may still show what the renderer could not.
              errorBuilder: (context, _, _) =>
                  htmlPhotoFallback(
                    bytes: data,
                    cover: false,
                    onFailed: () => diagnostics.record(
                      'photo',
                      'photo.viewer.failed',
                      'A photo format could not be shown here',
                    ),
                  ) ??
                  Text(MediaStrings.photoFormatNotShown, style: TextStyle(color: ink)),
            ),
          ),
        );
        final controller = zoom;
        if (controller == null) return picture;
        return GestureDetector(
          onDoubleTapDown: (d) => onTapDown(d.localPosition),
          onDoubleTap: onDoubleTap,
          child: InteractiveViewer(
            transformationController: controller,
            panEnabled: zoomed,
            minScale: 1,
            maxScale: _maxZoom,
            child: picture,
          ),
        );
      },
    );
  }
}
