// One photo: its reserved frame, lazy loading and decoding at the size it is shown. Uses
// AttachmentImageProvider so Flutter's ImageCache serves scrolled-back photos synchronously on
// frame 1 with zero skeleton flash and zero re-decode. When a photo cannot be downloaded, opened
// or shown, the frame says which, and offers Try again.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/diagnostics.dart';
import '../../state/mime.dart';
import '../../state/models.dart';
import '../../state/settings_device.dart';
import '../strings/media.dart';
import '../theme/skeleton.dart';
import '../theme/theme.dart';
import 'attachment_image_provider.dart';
import 'chrome.dart';
import 'image_viewer.dart';
import 'layout.dart';
import 'media_host.dart';
import 'photo_errors.dart';
import 'photo_html.dart';

/// Maximum decode edge for inline chat photos, preventing huge GPU textures on tall screenshots.
const int _kMaxTileDecodePx = 1600;

/// A photo in a frame of [size]. The frame exists before the bytes arrive, so nothing moves when
/// they do. Static images are decoded bounded by both width and height; animated images keep all
/// frames intact.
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

class _ImageTileState extends State<ImageTile> with SingleTickerProviderStateMixin {
  static const int _lastStep = 3;

  late final AnimationController _fade = AnimationController(vsync: this, value: 0);
  late final CurvedAnimation _fadeCurve = CurvedAnimation(parent: _fade, curve: YapMotion.enter);

  /// Changing it restarts decoding/fetching on explicit retry.
  int _generation = 0;

  /// Guards against stale callbacks after the tile switches to another attachment or retries.
  int _loadGen = 0;

  /// Fallback ladder for decode errors:
  ///   0: bounded decode via AttachmentImageProvider
  ///   1: full-resolution decode via AttachmentImageProvider
  ///   2: browser <img> fallback on web (HEIC/AVIF)
  ///   3: calm decode failure tile with Try again
  int _step = 0;

  bool _userRequestedLoad = false;
  Object? _loadError;
  Uint8List? _lastBytes;
  bool _hasFrame = false;
  bool _syncLoaded = false;

  ValueListenable<bool>? _scrollingNotifier;
  AttachmentImageKey? _lastCacheKey;

  Attachment get a => widget.attachment;

  /// Photos load by themselves when the device rule says so, and when they are not too large.
  bool get _autoLoads => widget.host.autoLoad.images && a.size <= kAutoLoadImageBytes;

  bool get _shouldLoad => (widget.autoLoad && _autoLoads) || _userRequestedLoad;

  @override
  void didUpdateWidget(ImageTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.id != widget.attachment.id) {
      _detachScrollListener();
      _loadGen++;
      _generation = 0;
      _step = 0;
      _userRequestedLoad = false;
      _loadError = null;
      _lastBytes = null;
      _hasFrame = false;
      _syncLoaded = false;
      _lastCacheKey = null;
      _fade.value = 0;
    }
  }

  @override
  void dispose() {
    _detachScrollListener();
    _fadeCurve.dispose();
    _fade.dispose();
    super.dispose();
  }

  void _attachScrollListener(BuildContext context) {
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
      if (mounted) setState(() {});
    }
  }

  void _retry() {
    final key = _lastCacheKey;
    if (key != null) {
      PaintingBinding.instance.imageCache.evict(key);
    }
    _detachScrollListener();
    setState(() {
      _loadGen++;
      _generation++;
      _step = 0;
      _userRequestedLoad = true;
      _loadError = null;
      _lastBytes = null;
      _hasFrame = false;
      _syncLoaded = false;
      _fade.value = 0;
    });
  }

  void _logLoadFailure(Object e) => diagnostics.record('photo', photoLoadCode(e), 'A photo could not be loaded');

  /// Moves on from decode [step] (once). Runs after the current build, never during it.
  void _failedAt(int step, int gen) {
    scheduleMicrotask(() {
      if (!mounted || _loadGen != gen || _step != step) return;
      setState(() {
        _step = step + 1;
        _hasFrame = false;
        _syncLoaded = false;
        _fade.value = 0;
      });
      if (_step == _lastStep) {
        diagnostics.record('photo', 'photo.decode.failed', 'A photo format could not be shown here');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeWidth = math.max(1, math.min(_kMaxTileDecodePx, (widget.size.width * dpr).ceil()));
    final decodeHeight = math.max(1, math.min(_kMaxTileDecodePx, (widget.size.height * dpr).ceil()));
    final isAnimatedHint = a.mime.toLowerCase() == 'image/gif' || a.name.toLowerCase().endsWith('.gif');
    final reduced = YapMotion.reduced(context);

    Widget content;
    if (!_shouldLoad) {
      _detachScrollListener();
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
    } else if (_loadError != null) {
      _detachScrollListener();
      content = _failure(context, photoLoadMessage(_loadError!), _retry);
    } else if (_step == 2) {
      _detachScrollListener();
      final bytes = _lastBytes ?? widget.host.peekBytes(a);
      final gen = _loadGen;
      final html = bytes == null
          ? null
          : htmlPhotoFallback(
              bytes: bytes,
              cover: widget.fit == BoxFit.cover,
              onFailed: () => _failedAt(2, gen),
            );
      if (html == null) {
        _failedAt(2, gen);
        content = _loading(widget.size);
      } else {
        content = html;
      }
    } else if (_step >= _lastStep) {
      _detachScrollListener();
      content = _failure(context, MediaStrings.photoFormatNotShown, _retry);
    } else {
      final gen = _loadGen;
      final provider = AttachmentImageProvider(
        host: widget.host,
        attachment: a,
        decodeWidth: _step == 0 && !isAnimatedHint ? decodeWidth : null,
        decodeHeight: _step == 0 && !isAnimatedHint ? decodeHeight : null,
        isAnimatedHint: isAnimatedHint,
        generation: _generation,
        isStillNeeded: () => mounted && _loadGen == gen,
        onBytesLoaded: (bytes) {
          if (_loadGen == gen) _lastBytes = bytes;
        },
        onLoadError: (e) {
          if (mounted && _loadGen == gen) {
            _logLoadFailure(e);
            setState(() => _loadError = e);
          }
        },
      );
      _lastCacheKey = provider.cacheKey;

      final cacheStatus = PaintingBinding.instance.imageCache.statusForKey(provider.cacheKey);
      final cachedInImageCache = (cacheStatus.keepAlive || cacheStatus.live) && !cacheStatus.pending;
      final cachedInMemory = cachedInImageCache || widget.host.peekBytes(a) != null;

      if (!cachedInMemory && !_userRequestedLoad && Scrollable.recommendDeferredLoadingForContext(context)) {
        _attachScrollListener(context);
        content = _loading(widget.size);
      } else {
        _detachScrollListener();
        if (cachedInImageCache) {
          _syncLoaded = true;
        }
        content = Image(
          image: provider,
          fit: widget.fit,
          width: widget.size.width,
          height: widget.size.height,
          gaplessPlayback: true,
          opacity: (_syncLoaded || reduced) ? null : _fadeCurve,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (frame == null) return _loading(widget.size);
            if (!_hasFrame) {
              _hasFrame = true;
              if (wasSynchronouslyLoaded || YapMotion.reduced(context)) {
                _syncLoaded = true;
                if (_fade.value != 1.0) {
                  SchedulerBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _fade.value = 1.0;
                  });
                }
              } else {
                _fade.duration = YapMotion.duration(context, YapMotion.medium);
                SchedulerBinding.instance.addPostFrameCallback((_) {
                  if (mounted && _hasFrame && !_syncLoaded) {
                    _fade.forward(from: 0);
                  }
                });
              }
            }
            return child;
          },
          errorBuilder: (context, error, _) {
            if (error is AttachmentLoadException) {
              if (_loadError == null) {
                scheduleMicrotask(() {
                  if (mounted && _loadGen == gen && _loadError == null) {
                    _logLoadFailure(error.cause);
                    setState(() => _loadError = error.cause);
                  }
                });
              }
              return _failure(context, photoLoadMessage(error.cause), _retry);
            }
            _failedAt(_step, gen);
            return _loading(widget.size);
          },
        );
      }
    }

    final tap = widget.onTap;
    final showTapRipple = tap != null && _shouldLoad && _loadError == null && _step < _lastStep;
    final framed = SizedBox(
      width: widget.size.width,
      height: widget.size.height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          content,
          if (widget.overlay != null) widget.overlay!,
          if (showTapRipple)
            Positioned.fill(
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(onTap: tap),
              ),
            ),
        ],
      ),
    );
    return Semantics(
      button: tap != null,
      image: true,
      label: MediaStrings.photoLabel(a.name),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: framed,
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
