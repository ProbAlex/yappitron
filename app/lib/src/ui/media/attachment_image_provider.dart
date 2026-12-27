// ImageProvider backed by MediaHost + Flutter's ImageCache.
//
// Keyed by (attachmentId, decodeWidth, decodeHeight, isAnimatedHint, generation) so
// scrolling back over a cached photo renders synchronously on frame 1 with zero
// skeleton flash and zero re-decode even if raw bytes were evicted from _blobCache.
// Animated images (GIF, animated WebP, APNG) bypass target resize so all frames
// stay intact; static images are bounded by both width and height while preserving
// aspect ratio (preventing 24+ MB tall-screenshot GPU textures).

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../state/models.dart';
import '../../state/photo_plan.dart';
import 'media_host.dart';

/// Wraps an attachment fetch/decrypt error so widgets can distinguish network/decrypt
/// failures from image codec decode failures.
class AttachmentLoadException implements Exception {
  const AttachmentLoadException(this.cause);
  final Object cause;

  @override
  String toString() => 'AttachmentLoadException($cause)';
}

/// Computes aspect-preserving decode dimensions bounded by both [maxWidth] and [maxHeight],
/// never upscaling past the image's intrinsic pixel dimensions.
({int width, int height}) computeBoundedDecodeSize({
  required int intrinsicWidth,
  required int intrinsicHeight,
  int? maxWidth,
  int? maxHeight,
}) {
  if (intrinsicWidth <= 0 || intrinsicHeight <= 0) {
    return (
      width: math.max(1, maxWidth ?? 1),
      height: math.max(1, maxHeight ?? 1),
    );
  }
  var scale = 1.0;
  if (maxWidth != null && maxWidth > 0 && intrinsicWidth > maxWidth) {
    scale = math.min(scale, maxWidth / intrinsicWidth);
  }
  if (maxHeight != null && maxHeight > 0 && intrinsicHeight > maxHeight) {
    scale = math.min(scale, maxHeight / intrinsicHeight);
  }
  final targetW = math.max(1, (intrinsicWidth * scale).round());
  final targetH = math.max(1, (intrinsicHeight * scale).round());
  return (width: targetW, height: targetH);
}

/// Cache key in Flutter's [ImageCache] for an encrypted chat photo attachment.
@immutable
class AttachmentImageKey {
  const AttachmentImageKey({
    required this.attachmentId,
    required this.decodeWidth,
    required this.decodeHeight,
    this.isAnimatedHint = false,
    this.generation = 0,
  });

  final String attachmentId;
  final int? decodeWidth;
  final int? decodeHeight;
  final bool isAnimatedHint;
  final int generation;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AttachmentImageKey &&
          other.attachmentId == attachmentId &&
          other.decodeWidth == decodeWidth &&
          other.decodeHeight == decodeHeight &&
          other.isAnimatedHint == isAnimatedHint &&
          other.generation == generation;

  @override
  int get hashCode => Object.hash(
        attachmentId,
        decodeWidth,
        decodeHeight,
        isAnimatedHint,
        generation,
      );

  @override
  String toString() =>
      'AttachmentImageKey($attachmentId, ${decodeWidth}x$decodeHeight, anim:$isAnimatedHint, gen:$generation)';
}

/// Decodes a chat [Attachment] through [MediaHost] into Flutter's [ImageCache].
class AttachmentImageProvider extends ImageProvider<AttachmentImageKey> {
  const AttachmentImageProvider({
    required this.host,
    required this.attachment,
    this.decodeWidth,
    this.decodeHeight,
    this.isAnimatedHint = false,
    this.generation = 0,
    this.scale = 1.0,
    this.isStillNeeded,
    this.onBytesLoaded,
    this.onLoadError,
  });

  final MediaHost host;
  final Attachment attachment;
  final int? decodeWidth;
  final int? decodeHeight;
  final bool isAnimatedHint;
  final int generation;
  final double scale;
  final bool Function()? isStillNeeded;
  final void Function(Uint8List bytes)? onBytesLoaded;
  final void Function(Object error)? onLoadError;

  AttachmentImageKey get cacheKey => AttachmentImageKey(
        attachmentId: attachment.id,
        decodeWidth: decodeWidth,
        decodeHeight: decodeHeight,
        isAnimatedHint: isAnimatedHint,
        generation: generation,
      );

  @override
  Future<AttachmentImageKey> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<AttachmentImageKey>(cacheKey);

  @override
  ImageStreamCompleter loadImage(
    AttachmentImageKey key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: scale,
      debugLabel: 'AttachmentImageProvider(${key.attachmentId})',
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<AttachmentImageKey>('Image key', key),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    AttachmentImageKey key,
    ImageDecoderCallback decode,
  ) async {
    void evictFailed() {
      PaintingBinding.instance.imageCache.evict(key);
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    }

    final Uint8List bytes;
    final peeked = host.peekBytes(attachment);
    if (peeked != null) {
      bytes = peeked;
    } else {
      try {
        bytes = await host.loadWithCancel(
          attachment,
          isStillNeeded: isStillNeeded,
        );
      } catch (e) {
        evictFailed();
        onLoadError?.call(e);
        throw AttachmentLoadException(e);
      }
    }

    onBytesLoaded?.call(bytes);

    final format = sniffPhotoFormat(bytes);
    final animated = key.isAnimatedHint ||
        format == PhotoFormat.gif ||
        photoIsAnimated(bytes, format);

    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      if (animated || (key.decodeWidth == null && key.decodeHeight == null)) {
        return await decode(buffer);
      }

      return await decode(
        buffer,
        getTargetSize: (int intrinsicWidth, int intrinsicHeight) {
          final target = computeBoundedDecodeSize(
            intrinsicWidth: intrinsicWidth,
            intrinsicHeight: intrinsicHeight,
            maxWidth: key.decodeWidth,
            maxHeight: key.decodeHeight,
          );
          return ui.TargetImageSize(width: target.width, height: target.height);
        },
      );
    } catch (_) {
      evictFailed();
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AttachmentImageProvider &&
          other.cacheKey == cacheKey &&
          other.scale == scale;

  @override
  int get hashCode => Object.hash(cacheKey, scale);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'AttachmentImageProvider')}($cacheKey, scale: ${scale.toStringAsFixed(1)})';
}
