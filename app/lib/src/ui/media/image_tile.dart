// One photo: its reserved frame, lazy loading and decoding at the size it is shown.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/models.dart';
import '../../state/mime.dart';
import '../strings/media.dart';
import '../../state/settings_device.dart';
import 'layout.dart';
import 'media_host.dart';
import 'image_viewer.dart';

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

  Attachment get a => widget.attachment;

  /// Photos load by themselves when the device rule says so, and when they are not too large.
  bool get _autoLoads => widget.host.autoLoad.images && a.size <= kAutoLoadImageBytes;

  @override
  void initState() {
    super.initState();
    if (widget.autoLoad && _autoLoads) {
      _bytes = widget.host.load(a);
    }
  }

  void _retry() {
    setState(() {
      _bytes = widget.host.load(a);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeWidth = math.max(1, (widget.size.width * dpr).ceil());
    final bytes = _bytes;

    Widget placeholder(Widget child) => ColoredBox(
      color: scheme.surfaceContainerHigh,
      child: Center(
        child: Padding(padding: const EdgeInsets.all(8), child: child),
      ),
    );

    Widget content;
    if (bytes == null) {
      content = placeholder(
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
            return placeholder(
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.broken_image_outlined, color: scheme.onSurfaceVariant),
                  Text(
                    snap.error is ApiException ? (snap.error as ApiException).message : MediaStrings.couldNotLoadPhoto,
                    textAlign: TextAlign.center,
                  ),
                  TextButton(onPressed: _retry, child: const Text(MediaStrings.tryAgain)),
                ],
              ),
            );
          }
          final data = snap.data;
          if (data == null) {
            return placeholder(const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)));
          }
          return Image.memory(
            data,
            fit: widget.fit,
            width: widget.size.width,
            height: widget.size.height,
            cacheWidth: decodeWidth,
            gaplessPlayback: true,
            errorBuilder: (context, _, _) => placeholder(
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.broken_image_outlined, color: scheme.onSurfaceVariant),
                  const Text(MediaStrings.couldNotLoadPhoto, textAlign: TextAlign.center),
                ],
              ),
            ),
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
