// An inline video: a poster frame with a play button, then controls. Nothing plays until the
// person asks, and nothing plays with sound by itself. A video that cannot be downloaded, opened or
// played says why and offers Save; Try again is offered where another attempt can help.

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../state/attachment_failure.dart';
import '../../state/diagnostics.dart';
import '../../state/models.dart';
import '../../state/mime.dart';
import '../strings/media.dart';
import 'layout.dart';
import 'media_host.dart';
import 'video_file.dart';

/// Larger videos are not opened in the browser: they need too much memory on a phone.
const maxInlineVideoBytes = 150 * 1024 * 1024;

class VideoCard extends StatefulWidget {
  const VideoCard({super.key, required this.host, required this.attachment, required this.maxWidth});
  final MediaHost host;
  final Attachment attachment;
  final double maxWidth;

  @override
  State<VideoCard> createState() => _VideoCardState();
}

enum _Stage { poster, loading, ready }

/// Why a video cannot be shown.
enum _Problem { network, decrypt, gone, unsupported, tooLarge }

class _VideoCardState extends State<VideoCard> {
  _Stage _stage = _Stage.poster;
  StagedVideo? _video;
  bool _disposed = false;
  bool _downloading = false;

  /// Set after the last attempt to play (false: the last attempt was a download).
  bool _playAttempted = false;
  _Problem? _problem;

  /// The decrypted bytes after a download. Kept only until the video is handed to the player, and
  /// never in the app's blob cache, so a large video is not held in memory twice.
  Uint8List? _bytes;

  Attachment get a => widget.attachment;

  /// A video waits for a tap to download unless the device rule loads videos by themselves.
  bool get _needsTap => !widget.host.autoLoad.videos && _bytes == null;

  /// What already rules the video out before anything is downloaded.
  _Problem? get _preflight {
    if (a.size > maxInlineVideoBytes) return _Problem.tooLarge;
    if (inlineVideoSupported && !canPlayVideo(a.mime)) return _Problem.unsupported;
    return null;
  }

  @override
  void initState() {
    super.initState();
    final ruledOut = _preflight;
    if (ruledOut != null) {
      _problem = ruledOut;
      _record(ruledOut);
    } else if (widget.host.autoLoad.videos) {
      _download();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _bytes = null;
    _video?.release();
    super.dispose();
  }

  void _set(VoidCallback change) {
    if (!_disposed) setState(change);
  }

  _Problem _problemOf(Object e, _Problem otherwise) => switch (e) {
    AttachmentException(failure: AttachmentFailure.network) => _Problem.network,
    AttachmentException(failure: AttachmentFailure.decrypt) => _Problem.decrypt,
    AttachmentException(failure: AttachmentFailure.gone) => _Problem.gone,
    _ => otherwise,
  };

  /// Records [p] for the Diagnostics screen. The record holds a code only: no name, no size, no content.
  void _record(_Problem p) {
    final code = switch (p) {
      _Problem.network => 'video.load.network',
      _Problem.decrypt => 'video.load.decrypt',
      _Problem.gone => 'video.load.gone',
      _Problem.unsupported => 'video.unsupported',
      _Problem.tooLarge => 'video.too.large',
    };
    diagnostics.record('video', code, 'A video could not be shown');
  }

  void _failed(_Problem p) {
    _record(p);
    _set(() {
      _problem = p;
      _downloading = false;
      _stage = _Stage.poster;
    });
  }

  /// Downloads the video (shows progress), keeping the bytes for Play.
  Future<void> _download() async {
    if (_downloading || _bytes != null) return;
    _set(() {
      _downloading = true;
      _playAttempted = false;
      _problem = null;
    });
    try {
      final bytes = await widget.host.loadOnce(a);
      _set(() {
        _bytes = bytes;
        _downloading = false;
      });
    } catch (e) {
      _failed(_problemOf(e, _Problem.network));
    }
  }

  Future<void> _play() async {
    if (_stage == _Stage.loading) return;
    if (!inlineVideoSupported) {
      await _openOutside();
      return;
    }
    _set(() {
      _stage = _Stage.loading;
      _playAttempted = true;
      _problem = null;
    });
    StagedVideo? staged;
    try {
      final Uint8List bytes = _bytes ?? await widget.host.loadOnce(a);
      _bytes = null; // from here the player's own copy is used
      staged = await stageVideo(bytes, a.name, a.mime);
      await staged.controller.initialize();
      staged.prepareElement();
      if (_disposed) {
        await staged.release();
        return;
      }
      staged.controller.addListener(_onTick);
      _video = staged;
      await staged.controller.play();
      _set(() => _stage = _Stage.ready);
    } catch (e) {
      await staged?.release();
      _video = null;
      // Errors from the player (unsupported codec, damaged file) are "unsupported" here.
      _failed(_problemOf(e, _Problem.unsupported));
    }
  }

  Future<void> _openOutside() async {
    _set(() {
      _stage = _Stage.loading;
      _playAttempted = true;
      _problem = null;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final bytes = _bytes ?? await widget.host.loadOnce(a);
      _bytes = null;
      await openVideoExternally(bytes, a.name, a.mime);
      messenger?.showSnackBar(const SnackBar(content: Text(MediaStrings.videoOpened)));
      _set(() => _stage = _Stage.poster);
    } catch (e) {
      _failed(_problemOf(e, _Problem.unsupported));
    }
  }

  void _retry() {
    final playing = _playAttempted;
    _set(() => _problem = null);
    if (playing) {
      _play();
    } else {
      _download();
    }
  }

  void _onTick() {
    if (!_disposed) setState(() {});
  }

  void _togglePlay() {
    final c = _video?.controller;
    if (c == null) return;
    c.value.isPlaying ? c.pause() : c.play();
  }

  void _fullScreen() {
    final c = _video?.controller;
    if (c == null) return;
    showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        backgroundColor: Theme.of(context).colorScheme.inverseSurface,
        child: Stack(
          children: [
            Center(
              child: AspectRatio(aspectRatio: _ratioOf(c), child: VideoPlayer(c)),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton(
                tooltip: MediaStrings.exitFullScreen,
                color: Theme.of(context).colorScheme.onInverseSurface,
                icon: const Icon(Icons.fullscreen_exit),
                onPressed: () => Navigator.pop(context),
              ),
            ),
            Positioned(left: 0, right: 0, bottom: 0, child: _VideoControls(controller: c, onFullScreen: null)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ratio = kVideoRatio;
    final frame = boxForRatio(widget.maxWidth, ratio);
    final c = _video?.controller;
    final ready = _stage == _Stage.ready && c != null && c.value.isInitialized;

    final Widget picture;
    if (ready) {
      picture = GestureDetector(
        onTap: _togglePlay,
        child: ColoredBox(
          color: scheme.scrim,
          child: Center(
            child: AspectRatio(aspectRatio: _ratioOf(c), child: VideoPlayer(c)),
          ),
        ),
      );
    } else {
      picture = ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Center(child: _stateView(context)),
      );
    }

    final caption = inlineVideoSupported
        ? formatBytes(a.size)
        : '${formatBytes(a.size)} · ${MediaStrings.videoOpensOutside}';
    return Semantics(
      container: true,
      label: MediaStrings.videoLabel(a.name),
      child: SizedBox(
        width: frame.width,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: frame.width, height: frame.height, child: picture),
                if (ready) _VideoControls(controller: c, onFullScreen: _fullScreen),
                Container(
                  color: scheme.surfaceContainerHigh,
                  padding: const EdgeInsets.fromLTRB(10, 2, 2, 2),
                  child: Row(
                    children: [
                      Icon(Icons.movie_outlined, size: 18, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${a.name} · $caption',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ),
                      IconButton(
                        tooltip: MediaStrings.saveFile,
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.download, size: 20),
                        onPressed: () => widget.host.save(context, a),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// What the picture area shows when the video is not playing: progress, the reason it cannot be
  /// shown, a download button, or the play button.
  Widget _stateView(BuildContext context) {
    final problem = _problem;
    if (problem != null) return _problemView(context, problem);
    if (_downloading) {
      return _progress(context, MediaStrings.videoDownloading(formatBytes(a.size)));
    }
    if (_stage == _Stage.loading) return _progress(context, null);
    if (_needsTap) {
      return TextButton.icon(
        onPressed: _download,
        icon: const Icon(Icons.download_outlined),
        label: Text(MediaStrings.tapToDownload(formatBytes(a.size))),
      );
    }
    return Semantics(
      button: true,
      label: MediaStrings.playVideo,
      child: IconButton.filled(
        tooltip: MediaStrings.playVideo,
        iconSize: 32,
        icon: const Icon(Icons.play_arrow),
        onPressed: _play,
      ),
    );
  }

  Widget _progress(BuildContext context, String? text) {
    final spinner = const SizedBox(width: 32, height: 32, child: CircularProgressIndicator(strokeWidth: 2));
    if (text == null) return spinner;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          spinner,
          const SizedBox(height: 8),
          Text(text, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }

  Widget _problemView(BuildContext context, _Problem p) {
    final message = switch (p) {
      _Problem.network => MediaStrings.videoNetworkError,
      _Problem.decrypt => MediaStrings.videoCouldNotDecrypt,
      _Problem.gone => MediaStrings.videoGone,
      _Problem.unsupported => MediaStrings.videoCouldNotPlay,
      _Problem.tooLarge => MediaStrings.videoTooLarge,
    };
    // Retry only where another attempt can help: not for a file that is too large, and not for a
    // format this browser cannot play before anything is downloaded.
    final canRetry = p == _Problem.network || p == _Problem.decrypt || (p == _Problem.unsupported && _playAttempted);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              if (canRetry) TextButton(onPressed: _retry, child: const Text(MediaStrings.tryAgain)),
              TextButton.icon(
                onPressed: () => widget.host.save(context, a),
                icon: const Icon(Icons.download, size: 18),
                label: const Text(MediaStrings.saveVideo),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

double _ratioOf(VideoPlayerController c) {
  final r = c.value.aspectRatio;
  return r > 0 ? r : kVideoRatio;
}

/// Play or pause, a seek bar with the time, mute, and full screen when offered.
class _VideoControls extends StatelessWidget {
  const _VideoControls({required this.controller, required this.onFullScreen});
  final VideoPlayerController controller;
  final VoidCallback? onFullScreen;

  @override
  Widget build(BuildContext context) {
    // The controller is a ValueNotifier: the bar redraws as the video plays and seeks.
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (context, v, _) => _bar(context, v),
    );
  }

  Widget _bar(BuildContext context, VideoPlayerValue v) {
    final scheme = Theme.of(context).colorScheme;
    final total = v.duration.inMilliseconds;
    final pos = v.position.inMilliseconds.clamp(0, total > 0 ? total : 0);
    return ColoredBox(
      color: scheme.surfaceContainerHigh,
      child: Row(
        children: [
          IconButton(
            tooltip: v.isPlaying ? MediaStrings.pauseVideo : MediaStrings.playVideo,
            visualDensity: VisualDensity.compact,
            icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
            onPressed: () => v.isPlaying ? controller.pause() : controller.play(),
          ),
          Expanded(
            child: Slider(
              label: MediaStrings.seekVideo,
              value: total > 0 ? pos / total : 0,
              onChanged: total > 0 ? (f) => controller.seekTo(Duration(milliseconds: (f * total).round())) : null,
            ),
          ),
          Text('${_clock(v.position)} / ${_clock(v.duration)}', style: Theme.of(context).textTheme.labelSmall),
          IconButton(
            tooltip: v.volume == 0 ? MediaStrings.unmute : MediaStrings.mute,
            visualDensity: VisualDensity.compact,
            icon: Icon(v.volume == 0 ? Icons.volume_off : Icons.volume_up),
            onPressed: () => controller.setVolume(v.volume == 0 ? 1 : 0),
          ),
          if (onFullScreen != null)
            IconButton(
              tooltip: MediaStrings.fullScreen,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.fullscreen),
              onPressed: onFullScreen,
            ),
        ],
      ),
    );
  }
}

String _clock(Duration d) {
  final s = d.inSeconds;
  final m = s ~/ 60, r = s % 60;
  return '$m:${r.toString().padLeft(2, '0')}';
}
