// One photo: its reserved frame, lazy loading and decoding at the size it is shown. When a photo
// cannot be downloaded, opened or shown, the frame says which, and offers Try again.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../state/diagnostics.dart';
import '../../state/models.dart';
import '../../state/mime.dart';
import '../../state/settings_device.dart';
import '../strings/media.dart';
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
    this.radius = 12,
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

  Attachment get a => widget.attachment;

  /// Photos load by themselves when the device rule says so, and when they are not too large.
  bool get _autoLoads => widget.host.autoLoad.images && a.size <= kAutoLoadImageBytes;

  @override
  void initState() {
    super.initState();
    if (widget.autoLoad && _autoLoads) _load();
  }

  void _load() {
    final f = widget.host.load(a);
    _bytes = f;
    // Only records the failure; the frame shows it.
    f.then((_) {}, onError: (Object e) => _logLoadFailure(e));
  }

  void _retry() => setState(_load);

  void _logLoadFailure(Object e) => diagnostics.record('photo', photoLoadCode(e), 'A photo could not be loaded');

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeWidth = math.max(1, (widget.size.width * dpr).ceil());
    final bytes = _bytes;

    Widget content;
    if (bytes == null) {
      content = _framed(
        scheme,
        TextButton.icon(
          onPressed: _retry,
          icon: const Icon(Icons.download_outlined),
          label: Text(MediaStrings.tapToDownload(formatBytes(a.size))),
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
          if (data == null) {
            return _framed(
              scheme,
              const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
            );
          }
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

Widget _framed(ColorScheme scheme, Widget child) => ColoredBox(
  color: scheme.surfaceContainerHigh,
  child: Center(
    child: Padding(padding: const EdgeInsets.all(8), child: child),
  ),
);

Widget _failure(BuildContext context, String message, VoidCallback onRetry) {
  final scheme = Theme.of(context).colorScheme;
  return _framed(
    scheme,
    // Scrolls rather than overflowing when the frame is a small thumbnail.
    SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.broken_image_outlined, color: scheme.onSurfaceVariant),
          Text(message, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
          TextButton(onPressed: onRetry, child: const Text(MediaStrings.tryAgain)),
        ],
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
          errorBuilder: (context, _, _) {
            _failedAt(0);
            return _framed(
              scheme,
              const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
            );
          },
        );
      case 1:
        return Image.memory(
          bytes,
          fit: widget.fit,
          width: widget.size.width,
          height: widget.size.height,
          gaplessPlayback: true,
          errorBuilder: (context, _, _) {
            _failedAt(1);
            return _framed(
              scheme,
              const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
            );
          },
        );
      case 2:
        final html = htmlPhotoFallback(bytes: bytes, cover: widget.fit == BoxFit.cover, onFailed: () => _failedAt(2));
        if (html == null) {
          _failedAt(2);
          return _framed(
            scheme,
            const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
          );
        }
        return html;
      default:
        return _failure(context, MediaStrings.photoFormatNotShown, widget.onRetry);
    }
  }
}

/// All photos of one message, laid out as one or a grid. [maxWidth] is the width media may take.
class ImageGroup extends StatelessWidget {
  const ImageGroup({super.key, required this.host, required this.images, required this.maxWidth});
  final MediaHost host;
  final List<Attachment> images;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (images.length == 1) {
      final a = images.first;
      final box = singleImageBox(maxWidth: maxWidth, width: a.width, height: a.height);
      return ImageTile(host: host, attachment: a, size: box, onTap: () => showImageViewer(context, host, images, 0));
    }
    final box = gridBox(maxWidth);
    final tiles = gridTiles(images.length, box);
    return SizedBox(
      width: box.width,
      height: box.height,
      child: Stack(
        children: [
          for (final t in tiles)
            Positioned.fromRect(
              rect: t.rect,
              child: ImageTile(
                host: host,
                attachment: images[t.index],
                size: t.rect.size,
                radius: 8,
                onTap: () => showImageViewer(context, host, images, t.index),
                overlay: t.overflow == 0
                    ? null
                    : ColoredBox(
                        color: scheme.inverseSurface.withValues(alpha: 0.6),
                        child: Center(
                          child: Text(
                            '+${t.overflow}',
                            style: TextStyle(color: scheme.onInverseSurface, fontSize: 22, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
              ),
            ),
        ],
      ),
    );
  }
}
