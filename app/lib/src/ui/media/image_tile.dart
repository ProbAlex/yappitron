// One photo: its reserved frame, lazy loading and decoding at the size it is shown. The frame is
// a skeleton until the picture is decoded, then it fades in. When a photo cannot be downloaded,
// opened or shown, the frame says which, and offers Try again.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../state/diagnostics.dart';
import '../../state/models.dart';
import '../../state/mime.dart';
import '../../state/settings_device.dart';
import '../strings/media.dart';
import '../theme/skeleton.dart';
import '../theme/theme.dart';
import 'chrome.dart';
import 'image_viewer.dart';
import 'layout.dart';
import 'media_host.dart';
import 'photo_errors.dart';
import 'photo_html.dart';

/// A photo in a frame of [size]. The frame exists before the bytes arrive, so nothing moves when
/// they do. Decoded at the frame's size (times the screen density), never at full resolution.
class ImageTile extends StatefulWidget {
  const ImageTile({
    super.key,
    required this.host,
    required this.attachment,
    required this.size,
    this.autoLoad = true,
    this.fit = BoxFit.cover,
    this.radius = kMediaRadius,
    this.onTap,
    this.overlay,
  });

  final MediaHost host;
  final Attachment attachment;
  final Size size;

  /// Load without asking (large files still wait for a tap).
  final bool autoLoad;
  final BoxFit fit;
  final double radius;
  final VoidCallback? onTap;

  /// Drawn over the photo, for example the "+N" count of a grid.
  final Widget? overlay;

  @override
  State<ImageTile> createState() => _ImageTileState();
}

class _ImageTileState extends State<ImageTile> {
  Future<Uint8List>? _bytes;

  /// Changing it restarts the decoding of the photo (see [_PhotoView]).
  int _generation = 0;

  /// Guards against stale error logging after the tile switches to another attachment.
  int _loadGen = 0;

  Attachment get a => widget.attachment;

  /// Photos load by themselves when the device rule says so, and when they are not too large.
  bool get _autoLoads => widget.host.autoLoad.images && a.size <= kAutoLoadImageBytes;

  @override
  void initState() {
    super.initState();
    if (widget.autoLoad && _autoLoads) _load();
  }

  @override
  void didUpdateWidget(ImageTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.id != widget.attachment.id) {
      _loadGen++;
      _generation++;
      _bytes = null;
      if (widget.autoLoad && _autoLoads) _load();
    }
  }

  void _load() {
    final gen = ++_loadGen;
    final f = widget.host.load(a);
    _bytes = f;
    // Only records the failure; the frame shows it.
    f.then((_) {}, onError: (Object e) {
      if (mounted && gen == _loadGen) _logLoadFailure(e);
    });
  }

  void _retry() => setState(_load);

  void _logLoadFailure(Object e) => diagnostics.record('photo', photoLoadCode(e), 'A photo could not be loaded');

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeWidth = math.max(1, (widget.size.width * dpr).ceil());
    final bytes = _bytes;

    Widget content;
    if (bytes == null) {
      content = MediaFrame(
        radius: 0,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(YapSpace.sm),
            child: TextButton.icon(
              onPressed: _retry,
              icon: const Icon(Icons.download_outlined),
              label: Text(
                MediaStrings.tapToDownload(formatBytes(a.size)),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      );
    } else {
      content = FutureBuilder<Uint8List>(
        future: bytes,
        builder: (context, snap) {
          if (snap.hasError) {
            return _failure(context, photoLoadMessage(snap.error!), _retry);
          }
          final data = snap.data;
          if (data == null) return _loading(widget.size);
          return _PhotoView(
            key: ValueKey(_generation),
            bytes: data,
            size: widget.size,
            fit: widget.fit,
            decodeWidth: decodeWidth,
            onRetry: () => setState(() => _generation++),
          );
        },
      );
    }

    final framed = SizedBox(
      width: widget.size.width,
      height: widget.size.height,
      child: Stack(fit: StackFit.expand, children: [content, if (widget.overlay != null) widget.overlay!]),
    );
    final tap = widget.onTap;
    return Semantics(
      button: tap != null,
      image: true,
      label: MediaStrings.photoLabel(a.name),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: tap == null ? framed : InkWell(onTap: tap, child: framed),
      ),
    );
  }
}

/// The skeleton that holds a photo's place while it loads or decodes. Same size as the frame.
Widget _loading(Size size) => YapSkeleton(width: size.width, height: size.height, radius: BorderRadius.zero);

Widget _failure(BuildContext context, String message, VoidCallback onRetry) {
  final c = context.yap;
  final text = Theme.of(context).textTheme;
  return MediaFrame(
    radius: 0,
    child: Center(
      // Scrolls rather than overflowing when the frame is a small thumbnail.
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(YapSpace.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: YapSpace.xxl + YapSpace.xs,
              height: YapSpace.xxl + YapSpace.xs,
              decoration: BoxDecoration(color: c.surface, shape: BoxShape.circle),
              child: Icon(Icons.broken_image_outlined, size: 20, color: c.textMuted),
            ),
            const SizedBox(height: YapSpace.xs),
            Text(
              message,
              textAlign: TextAlign.center,
              style: text.bodySmall?.copyWith(color: c.textMuted),
            ),
            TextButton(onPressed: onRetry, child: const Text(MediaStrings.tryAgain)),
          ],
        ),
      ),
    ),
  );
}

/// Shows decoded bytes. Each step that fails moves to the next, so a photo the Flutter renderer
/// cannot decode still has a chance:
///   0. decoded at the frame's size (cheap, the usual case);
///   1. decoded at full size (some decoders refuse the reduced size);
///   2. the browser's own image element (web only: HEIC, AVIF and other formats it knows);
///   3. nothing works: the frame says so, with Try again.
class _PhotoView extends StatefulWidget {
  const _PhotoView({
    super.key,
    required this.bytes,
    required this.size,
    required this.fit,
    required this.decodeWidth,
    required this.onRetry,
  });

  final Uint8List bytes;
  final Size size;
  final BoxFit fit;
  final int decodeWidth;
  final VoidCallback onRetry;

  @override
  State<_PhotoView> createState() => _PhotoViewState();
}

class _PhotoViewState extends State<_PhotoView> {
  static const _lastStep = 3;
  int _step = 0;

  /// Moves on from [step] (once). Runs after the current build, never during it.
  void _failedAt(int step) {
    scheduleMicrotask(() {
      if (!mounted || _step != step) return;
      setState(() => _step = step + 1);
      if (_step == _lastStep) {
        diagnostics.record('photo', 'photo.decode.failed', 'A photo format could not be shown here');
      }
    });
  }

  /// The skeleton until the first frame is decoded, then the picture fades in (at once with
  /// reduced motion, or when the frame was ready synchronously).
  Widget _fadeIn(BuildContext context, Widget child, int? frame, bool wasSynchronouslyLoaded) {
    if (frame == null) return _loading(widget.size);
    if (wasSynchronouslyLoaded) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: YapMotion.duration(context, YapMotion.medium),
      curve: YapMotion.enter,
      builder: (context, v, child) => Opacity(opacity: v, child: child),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final bytes = widget.bytes;
    switch (_step) {
      case 0:
        return Image.memory(
          bytes,
          fit: widget.fit,
          width: widget.size.width,
          height: widget.size.height,
          cacheWidth: widget.decodeWidth,
          gaplessPlayback: true,
          frameBuilder: _fadeIn,
          errorBuilder: (context, _, _) {
            _failedAt(0);
            return _loading(widget.size);
          },
        );
      case 1:
        return Image.memory(
          bytes,
          fit: widget.fit,
          width: widget.size.width,
          height: widget.size.height,
          gaplessPlayback: true,
          frameBuilder: _fadeIn,
          errorBuilder: (context, _, _) {
            _failedAt(1);
            return _loading(widget.size);
          },
        );
      case 2:
        final html = htmlPhotoFallback(bytes: bytes, cover: widget.fit == BoxFit.cover, onFailed: () => _failedAt(2));
        if (html == null) {
          _failedAt(2);
          return _loading(widget.size);
        }
        return html;
      default:
        return _failure(context, MediaStrings.photoFormatNotShown, widget.onRetry);
    }
  }
}

/// All photos of one message, laid out as one or a grid. [maxWidth] is the width media may take.
/// [gallery] is every picture and video of the chat, in order, for paging in the viewer (see
/// [showImageViewer]); without it the viewer pages through this message's photos only.
class ImageGroup extends StatelessWidget {
  const ImageGroup({super.key, required this.host, required this.images, required this.maxWidth, this.gallery});
  final MediaHost host;
  final List<Attachment> images;
  final double maxWidth;
  final List<Attachment>? gallery;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    if (images.length == 1) {
      final a = images.first;
      final box = singleImageBox(maxWidth: maxWidth, width: a.width, height: a.height);
      return ImageTile(
        key: ValueKey(a.id),
        host: host,
        attachment: a,
        size: box,
        onTap: () => showImageViewer(context, host, images, 0, gallery: gallery),
      );
    }
    final box = gridBox(maxWidth);
    final tiles = gridTiles(images.length, box);
    // One rounded shape for the whole group (iMessage style): the tiles inside keep square corners
    // and the small gap between them.
    return ClipRRect(
      borderRadius: BorderRadius.circular(kMediaRadius),
      child: SizedBox(
        width: box.width,
        height: box.height,
        child: Stack(
          children: [
            for (final t in tiles)
              Positioned.fromRect(
                rect: t.rect,
                child: ImageTile(
                  key: ValueKey(images[t.index].id),
                  host: host,
                  attachment: images[t.index],
                  size: t.rect.size,
                  radius: 0,
                  onTap: () => showImageViewer(context, host, images, t.index, gallery: gallery),
                  overlay: t.overflow == 0
                      ? null
                      : ColoredBox(
                          color: c.scrim.withValues(alpha: 0.5),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(YapSpace.xs),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '+${t.overflow}',
                                  style: TextStyle(
                                    color: YapColors.dark.text,
                                    fontSize: 24,
                                    fontWeight: FontWeight.w600,
                                    shadows: [Shadow(blurRadius: 8, color: YapColors.dark.scrim)],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
