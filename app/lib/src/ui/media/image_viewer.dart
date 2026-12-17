// Full-screen photo viewer: pinch and double-tap zoom, swipe or arrows between the photos of a
// message, save and close. Zoomed in, swiping pans the photo instead of turning the page.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/diagnostics.dart';
import '../../state/models.dart';
import '../strings/media.dart';
import 'media_host.dart';
import 'photo_errors.dart';
import 'photo_html.dart';

const _doubleTapZoom = 2.5;
const _maxZoom = 5.0;

Future<void> showImageViewer(BuildContext context, MediaHost host, List<Attachment> images, int index) {
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog.fullscreen(
      backgroundColor: Theme.of(context).colorScheme.inverseSurface,
      child: _ImageViewer(host: host, images: images, index: index),
    ),
  );
}

class _ImageViewer extends StatefulWidget {
  const _ImageViewer({required this.host, required this.images, required this.index});
  final MediaHost host;
  final List<Attachment> images;
  final int index;

  @override
  State<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<_ImageViewer> {
  late final PageController _pages = PageController(initialPage: widget.index);
  late final List<TransformationController> _zoom = [
    for (var i = 0; i < widget.images.length; i++) TransformationController()..addListener(_onZoomChanged),
  ];
  late int _page = widget.index;
  bool _zoomed = false;
  final _focus = FocusNode();
  final _loads = <int, Future<Uint8List>>{};
  Offset _lastTap = Offset.zero;

  /// Loaded once per photo, when first shown (the bytes are cached by the app as well).
  Future<Uint8List> _loadFor(int i) => _loads.putIfAbsent(i, () => widget.host.load(widget.images[i]));

  @override
  void dispose() {
    for (final z in _zoom) {
      z.dispose();
    }
    _pages.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onZoomChanged() {
    final zoomed = _zoom[_page].value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
  }

  void _turn(int to) {
    if (to < 0 || to >= widget.images.length) return;
    _pages.animateToPage(to, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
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
    final scheme = Theme.of(context).colorScheme;
    final count = widget.images.length;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    // Decoded at twice the screen width: sharp when zoomed a little, never the full original.
    final decodeWidth = (screenWidth * dpr * 2).round();
    final a = widget.images[_page];
    final wide = screenWidth >= 700;

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Stack(
        children: [
          PageView.builder(
            controller: _pages,
            physics: _zoomed ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
            itemCount: count,
            onPageChanged: (i) {
              setState(() {
                _page = i;
                _zoomed = _zoom[i].value.getMaxScaleOnAxis() > 1.01;
              });
            },
            itemBuilder: (context, i) {
              final zoom = _zoom[i];
              return _Page(
                bytes: _loadFor(i),
                decodeWidth: decodeWidth,
                zoom: zoom,
                onTapDown: (at) => _lastTap = at,
                onDoubleTap: () => _doubleTap(zoom),
                label: MediaStrings.photoLabel(widget.images[i].name),
              );
            },
          ),
          Positioned(
            top: 8,
            left: 8,
            right: 8,
            child: Row(
              children: [
                if (count > 1)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      MediaStrings.photoCount(_page + 1, count),
                      style: TextStyle(color: scheme.onInverseSurface),
                    ),
                  ),
                const Spacer(),
                IconButton(
                  tooltip: MediaStrings.savePhoto,
                  color: scheme.onInverseSurface,
                  icon: const Icon(Icons.download),
                  onPressed: () => widget.host.save(context, a),
                ),
                IconButton(
                  tooltip: MediaStrings.closeViewer,
                  color: scheme.onInverseSurface,
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          if (wide && count > 1 && _page > 0)
            Positioned(
              left: 8,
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
              right: 8,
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

class _Page extends StatelessWidget {
  const _Page({
    required this.bytes,
    required this.decodeWidth,
    required this.zoom,
    required this.onTapDown,
    required this.onDoubleTap,
    required this.label,
  });
  final Future<Uint8List> bytes;
  final int decodeWidth;
  final TransformationController zoom;
  final ValueChanged<Offset> onTapDown;
  final VoidCallback onDoubleTap;
  final String label;

  @override
  Widget build(BuildContext context) {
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
                style: TextStyle(color: Theme.of(context).colorScheme.onInverseSurface),
              ),
            );
          }
          return const Center(child: CircularProgressIndicator());
        }
        return GestureDetector(
          onDoubleTapDown: (d) => onTapDown(d.localPosition),
          onDoubleTap: onDoubleTap,
          child: InteractiveViewer(
            transformationController: zoom,
            minScale: 1,
            maxScale: _maxZoom,
            child: Center(
              child: Semantics(
                image: true,
                label: label,
                child: Image.memory(
                  data,
                  fit: BoxFit.contain,
                  cacheWidth: decodeWidth,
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
                      Text(
                        MediaStrings.photoFormatNotShown,
                        style: TextStyle(color: Theme.of(context).colorScheme.onInverseSurface),
                      ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
