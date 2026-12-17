// An inline video: a poster frame with a play button, then controls. Nothing plays until the
// person asks, and nothing plays with sound by itself.

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../state/models.dart';
import '../../state/mime.dart';
import '../strings/media.dart';
import 'layout.dart';
import 'media_host.dart';
import 'video_file.dart';

class VideoCard extends StatefulWidget {
  const VideoCard({super.key, required this.host, required this.attachment, required this.maxWidth});
  final MediaHost host;
  final Attachment attachment;
  final double maxWidth;

  @override
  State<VideoCard> createState() => _VideoCardState();
}

enum _Stage { poster, loading, ready, failed }

class _VideoCardState extends State<VideoCard> {
  _Stage _stage = _Stage.poster;
  StagedVideo? _video;
  bool _disposed = false;

  /// The bytes are on this device (loaded by themselves, or after a tap).
  bool _downloaded = false;

  Attachment get a => widget.attachment;

  /// A video waits for a tap to download unless the device rule loads videos by themselves.
  bool get _needsTap => !widget.host.autoLoad.videos && !_downloaded;

  @override
  void initState() {
    super.initState();
    if (widget.host.autoLoad.videos) _download();
  }

  /// Load the bytes into the blob cache (nothing is played).
  Future<void> _download() async {
    try {
      await widget.host.load(a);
      if (!_disposed) setState(() => _downloaded = true);
    } catch (_) {
      // Shown on the next try: the poster stays, and a tap tries again.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _video?.release();
    super.dispose();
  }

  void _set(_Stage s) {
    if (!_disposed) setState(() => _stage = s);
  }

  Future<void> _play() async {
    if (_stage == _Stage.loading) return;
    if (!inlineVideoSupported) {
      await _openOutside();
      return;
    }
    _set(_Stage.loading);
    StagedVideo? staged;
    try {
      final Uint8List bytes = await widget.host.load(a);
      staged = await stageVideo(bytes, a.name, a.mime);
      await staged.controller.initialize();
      if (_disposed) {
        await staged.release();
        return;
      }
      staged.controller.addListener(_onTick);
      _video = staged;
      await staged.controller.play();
      _set(_Stage.ready);
    } catch (_) {
      await staged?.release();
      _video = null;
      _set(_Stage.failed);
    }
  }

  Future<void> _openOutside() async {
    _set(_Stage.loading);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final bytes = await widget.host.load(a);
      await openVideoExternally(bytes, a.name, a.mime);
      messenger?.showSnackBar(const SnackBar(content: Text(MediaStrings.videoOpened)));
      _set(_Stage.poster);
    } catch (_) {
      _set(_Stage.failed);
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
        child: Center(
          child: switch (_stage) {
            _Stage.loading => const SizedBox(width: 32, height: 32, child: CircularProgressIndicator(strokeWidth: 2)),
            _Stage.failed => Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                MediaStrings.videoCouldNotPlay,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            _ when _needsTap => TextButton.icon(
              onPressed: _download,
              icon: const Icon(Icons.download_outlined),
              label: Text(MediaStrings.tapToDownload(formatBytes(a.size))),
            ),
            _ => Semantics(
              button: true,
              label: MediaStrings.playVideo,
              child: IconButton.filled(
                tooltip: MediaStrings.playVideo,
                iconSize: 32,
                icon: const Icon(Icons.play_arrow),
                onPressed: _play,
              ),
            ),
          },
        ),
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
