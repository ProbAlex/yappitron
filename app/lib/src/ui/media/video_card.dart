// An inline video: a poster frame with a play button, then controls. Nothing plays until the
// person asks, and nothing plays with sound by itself. A video that cannot be downloaded, opened or
// played says why and offers Save; Try again is offered where another attempt can help.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../state/attachment_failure.dart';
import '../../state/diagnostics.dart';
import '../../state/models.dart';
import '../../state/mime.dart';
import '../strings/media.dart';
import '../theme/skeleton.dart';
import '../theme/theme.dart';
import 'chrome.dart';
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
  int _loadGen = 0;
  bool _lastInitialized = false;
  double _lastAspectRatio = 0;
  bool _fullScreenOpen = false;
  VoidCallback? _closeFullScreen;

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
    _initForAttachment();
  }

  void _initForAttachment() {
    final ruledOut = _preflight;
    if (ruledOut != null) {
      _problem = ruledOut;
      _record(ruledOut);
    } else if (widget.host.autoLoad.videos) {
      _download();
    }
  }

  void _detachVideo() {
    final old = _video;
    _video = null;
    _lastInitialized = false;
    _lastAspectRatio = 0;
    if (old == null) return;
    old.controller.removeListener(_onTick);
    if (_fullScreenOpen) {
      // Fullscreen dialog still uses the controller; ask it to close and let its teardown release
      // the controller once its child listeners have unmounted.
      _closeFullScreen?.call();
    } else {
      unawaited(old.release());
    }
  }

  @override
  void didUpdateWidget(VideoCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.id != widget.attachment.id) {
      _loadGen++;
      _detachVideo();
      _bytes = null;
      _downloading = false;
      _playAttempted = false;
      _stage = _Stage.poster;
      _problem = null;
      _initForAttachment();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _loadGen++;
    _bytes = null;
    _detachVideo();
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
    final gen = _loadGen;
    final attachment = a;
    _set(() {
      _downloading = true;
      _playAttempted = false;
      _problem = null;
    });
    try {
      final bytes = await widget.host.loadOnce(attachment);
      if (_disposed || gen != _loadGen) return;
      _set(() {
        _bytes = bytes;
        _downloading = false;
      });
    } catch (e) {
      if (_disposed || gen != _loadGen) return;
      _failed(_problemOf(e, _Problem.network));
    }
  }

  Future<void> _play() async {
    if (_stage == _Stage.loading) return;
    if (!inlineVideoSupported) {
      await _openOutside();
      return;
    }
    final gen = _loadGen;
    final attachment = a;
    _set(() {
      _stage = _Stage.loading;
      _playAttempted = true;
      _problem = null;
    });
    StagedVideo? staged;
    var attached = false;
    try {
      final Uint8List bytes = _bytes ?? await widget.host.loadOnce(attachment);
      if (_disposed || gen != _loadGen) return;
      _bytes = null; // from here the player's own copy is used
      staged = await stageVideo(bytes, attachment.name, attachment.mime);
      await staged.controller.initialize();
      staged.prepareElement();
      if (_disposed || gen != _loadGen) {
        await staged.release();
        return;
      }
      _lastInitialized = staged.controller.value.isInitialized;
      _lastAspectRatio = staged.controller.value.aspectRatio;
      staged.controller.addListener(_onTick);
      _video = staged;
      attached = true;
      await staged.controller.play();
      if (_disposed || gen != _loadGen) return;
      _set(() => _stage = _Stage.ready);
    } catch (e) {
      if (attached) {
        if (identical(_video, staged)) {
          staged!.controller.removeListener(_onTick);
          _video = null;
          await staged.release();
        }
      } else {
        await staged?.release();
      }
      if (_disposed || gen != _loadGen) return;
      // Errors from the player (unsupported codec, damaged file) are "unsupported" here.
      _failed(_problemOf(e, _Problem.unsupported));
    }
  }

  Future<void> _openOutside() async {
    final gen = _loadGen;
    final attachment = a;
    _set(() {
      _stage = _Stage.loading;
      _playAttempted = true;
      _problem = null;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final bytes = _bytes ?? await widget.host.loadOnce(attachment);
      if (_disposed || gen != _loadGen) return;
      _bytes = null;
      await openVideoExternally(bytes, attachment.name, attachment.mime);
      if (_disposed || gen != _loadGen) return;
      messenger?.showSnackBar(const SnackBar(content: Text(MediaStrings.videoOpened)));
      _set(() => _stage = _Stage.poster);
    } catch (e) {
      if (_disposed || gen != _loadGen) return;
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
    if (_disposed) return;
    final c = _video?.controller;
    if (c == null) return;
    // _VideoControls already listens via ValueListenableBuilder; only rebuild VideoCard when
    // readiness or aspect ratio changes, not on every playback frame.
    final initialized = c.value.isInitialized;
    final ratio = c.value.aspectRatio;
    if (initialized != _lastInitialized || ratio != _lastAspectRatio) {
      _lastInitialized = initialized;
      _lastAspectRatio = ratio;
      setState(() {});
    }
  }

  void _togglePlay() {
    final c = _video?.controller;
    if (c == null) return;
    c.value.isPlaying ? c.pause() : c.play();
  }

  void _fullScreen() {
    final staged = _video;
    if (staged == null || _fullScreenOpen) return;
    _fullScreenOpen = true;
    var closed = false;
    void handleClosed() {
      if (closed) return;
      closed = true;
      _fullScreenOpen = false;
      _closeFullScreen = null;
      if (_disposed || _video != staged) {
        // Defer past the synchronous unmount pass so child VideoPlayer / ValueListenableBuilder
        // widgets remove their listeners before the controller is disposed.
        scheduleMicrotask(() => unawaited(staged.release()));
      }
    }

    unawaited(
      showDialog<void>(
        context: context,
        builder: (context) => _FullScreenVideoDialog(
          controller: staged.controller,
          onRegisterClose: (close) => _closeFullScreen = close,
          onClosed: handleClosed,
        ),
      ).whenComplete(handleClosed),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final frame = boxForRatio(widget.maxWidth, kVideoRatio);
    final ctrl = _video?.controller;
    final ready = _stage == _Stage.ready && ctrl != null && ctrl.value.isInitialized;

    final Widget picture;
    if (ready) {
      picture = GestureDetector(
        onTap: _togglePlay,
        child: ColoredBox(
          color: inkColor,
          child: Center(
            child: AspectRatio(aspectRatio: _ratioOf(ctrl), child: VideoPlayer(ctrl)),
          ),
        ),
      );
    } else {
      picture = ColoredBox(color: c.surfaceRaised, child: _stateView(context));
    }

    final caption = inlineVideoSupported
        ? formatBytes(a.size)
        : '${formatBytes(a.size)} · ${MediaStrings.videoOpensOutside}';
    final radius = BorderRadius.circular(kMediaRadius);
    return Semantics(
      container: true,
      label: MediaStrings.videoLabel(a.name),
      child: SizedBox(
        width: frame.width,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: radius,
            border: Border.all(color: c.divider),
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: frame.width,
                  height: frame.height,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      picture,
                      // The length once the player knows it, the size before that.
                      if (!ready)
                        Positioned(
                          left: 10,
                          bottom: 10,
                          child: MediaChip(label: formatBytes(a.size), icon: Icons.movie_outlined),
                        ),
                    ],
                  ),
                ),
                if (ready) _VideoControls(controller: ctrl, onFullScreen: _fullScreen),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    YapSpace.md,
                    YapSpace.xs,
                    YapSpace.xs,
                    YapSpace.xs,
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.movie_outlined, size: 18, color: c.textMuted),
                      const SizedBox(width: YapSpace.sm),
                      Expanded(
                        child: Text(
                          '${a.name} · $caption',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ),
                      IconButton(
                        tooltip: MediaStrings.saveFile,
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
  /// shown, a download button, or the play button. Behind all of them, a skeleton while bytes arrive.
  Widget _stateView(BuildContext context) {
    final problem = _problem;
    if (problem != null) return _problemView(context, problem);
    if (_downloading) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const YapSkeleton(height: double.infinity, radius: BorderRadius.zero),
          _progress(context, MediaStrings.videoDownloading(formatBytes(a.size))),
        ],
      );
    }
    if (_stage == _Stage.loading) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const YapSkeleton(height: double.infinity, radius: BorderRadius.zero),
          _progress(context, null),
        ],
      );
    }
    if (_needsTap) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(YapSpace.sm),
          child: TextButton.icon(
            onPressed: _download,
            icon: const Icon(Icons.download_outlined),
            label: Text(
              MediaStrings.tapToDownload(formatBytes(a.size)),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }
    return Center(child: _playButton());
  }

  /// The play button: a round piece of glass over the poster.
  Widget _playButton() => InkGlass(
    borderRadius: BorderRadius.circular(999),
    opacity: 0.5,
    child: SizedBox(
      width: 60,
      height: 60,
      child: IconButton(
        tooltip: MediaStrings.playVideo,
        iconSize: 34,
        color: YapColors.dark.text,
        icon: const Icon(Icons.play_arrow_rounded),
        onPressed: _play,
      ),
    ),
  );

  /// A glass ring with an indeterminate spinner, and the text under it when there is some.
  /// The download has no progress figure to show, so the spinner does not pretend to know one.
  Widget _progress(BuildContext context, String? text) {
    final ring = InkGlass(
      borderRadius: BorderRadius.circular(999),
      opacity: 0.5,
      child: SizedBox(
        width: 60,
        height: 60,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: CircularProgressIndicator(strokeWidth: 2.5, color: YapColors.dark.text),
        ),
      ),
    );
    if (text == null) return Center(child: ring);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ring,
          const SizedBox(height: 10),
          MediaChip(label: text),
        ],
      ),
    );
  }

  Widget _problemView(BuildContext context, _Problem p) {
    final c = context.yap;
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
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(YapSpace.md),
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          liveRegion: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.videocam_off_outlined, size: 28, color: c.textMuted),
              const SizedBox(height: YapSpace.xs),
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.textMuted),
              ),
              const SizedBox(height: YapSpace.xs),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: YapSpace.xs,
                runSpacing: YapSpace.xs,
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
        ),
      ),
    );
  }
}

double _ratioOf(VideoPlayerController c) {
  final r = c.value.aspectRatio;
  return r > 0 ? r : kVideoRatio;
}

class _FullScreenVideoDialog extends StatefulWidget {
  const _FullScreenVideoDialog({
    required this.controller,
    required this.onRegisterClose,
    required this.onClosed,
  });

  final VideoPlayerController controller;
  final ValueChanged<VoidCallback> onRegisterClose;
  final VoidCallback onClosed;

  @override
  State<_FullScreenVideoDialog> createState() => _FullScreenVideoDialogState();
}

class _FullScreenVideoDialogState extends State<_FullScreenVideoDialog> {
  bool _popping = false;

  @override
  void initState() {
    super.initState();
    widget.onRegisterClose(_requestClose);
  }

  void _requestClose() {
    if (_popping) return;
    _popping = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  @override
  void dispose() {
    widget.onClosed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return Dialog.fullscreen(
      backgroundColor: inkColor,
      child: Stack(
        children: [
          Center(
            child: ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: c,
              child: VideoPlayer(c),
              builder: (context, v, child) {
                final ratio = v.aspectRatio > 0 ? v.aspectRatio : kVideoRatio;
                return AspectRatio(aspectRatio: ratio, child: child);
              },
            ),
          ),
          Positioned(
            top: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              left: false,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: IconButton(
                  tooltip: MediaStrings.exitFullScreen,
                  color: YapColors.dark.text,
                  icon: const Icon(Icons.fullscreen_exit),
                  onPressed: () {
                    if (!_popping) {
                      _popping = true;
                      Navigator.pop(context);
                    }
                  },
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ColoredBox(
              color: context.yap.surface,
              child: SafeArea(
                top: false,
                child: _VideoControls(controller: c, onFullScreen: null),
              ),
            ),
          ),
        ],
      ),
    );
  }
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
    final c = context.yap;
    final total = v.duration.inMilliseconds;
    final pos = v.position.inMilliseconds.clamp(0, total > 0 ? total : 0);
    final progress = total > 0 ? pos / total : 0.0;
    return ColoredBox(
      color: c.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: YapSpace.xs),
        child: Row(
          children: [
            IconButton(
              tooltip: v.isPlaying ? MediaStrings.pauseVideo : MediaStrings.playVideo,
              icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
              onPressed: () => v.isPlaying ? controller.pause() : controller.play(),
            ),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _VideoScrubber(
                    progress: progress,
                    position: v.position,
                    duration: v.duration,
                    activeColor: c.accent,
                    inactiveColor: c.surfaceRaised,
                    onChanged: total > 0
                        ? (f) => controller.seekTo(Duration(milliseconds: (f * total).round()))
                        : null,
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: YapSpace.xs),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Text(
                          '${_clock(v.position)} / ${_clock(v.duration)}',
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: v.volume == 0 ? MediaStrings.unmute : MediaStrings.mute,
              icon: Icon(v.volume == 0 ? Icons.volume_off : Icons.volume_up),
              onPressed: () => controller.setVolume(v.volume == 0 ? 1 : 0),
            ),
            if (onFullScreen != null)
              IconButton(
                tooltip: MediaStrings.fullScreen,
                icon: const Icon(Icons.fullscreen),
                onPressed: onFullScreen,
              ),
          ],
        ),
      ),
    );
  }
}

/// Custom horizontal scrubber for video playback without a Material [Slider].
///
/// Material's Slider attaches a viewport-sized semantics [OverlayPortal] for its value indicator on
/// Flutter web, which intercepts pointer events over neighbouring buttons. This scrubber preserves
/// the slider role, formatted position value, screen-reader increment/decrement actions, and mouse,
/// touch and keyboard scrubbing without an overlay.
class _VideoScrubber extends StatefulWidget {
  const _VideoScrubber({
    required this.progress,
    required this.position,
    required this.duration,
    required this.activeColor,
    required this.inactiveColor,
    required this.onChanged,
  });

  final double progress;
  final Duration position;
  final Duration duration;
  final Color activeColor;
  final Color inactiveColor;
  final ValueChanged<double>? onChanged;

  @override
  State<_VideoScrubber> createState() => _VideoScrubberState();
}

class _VideoScrubberState extends State<_VideoScrubber> {
  static const double _step = 0.05;
  static const double _thumbRadius = 6;

  bool _focused = false;

  Duration _at(double fraction) => Duration(
    milliseconds: (widget.duration.inMilliseconds * fraction.clamp(0.0, 1.0)).round(),
  );

  void _seekBy(double delta) => widget.onChanged?.call((widget.progress + delta).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onChanged != null;
    final progress = widget.progress;
    return FocusableActionDetector(
      enabled: enabled,
      mouseCursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.arrowRight): _VideoSeekForwardIntent(),
        SingleActivator(LogicalKeyboardKey.arrowUp): _VideoSeekForwardIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft): _VideoSeekBackIntent(),
        SingleActivator(LogicalKeyboardKey.arrowDown): _VideoSeekBackIntent(),
      },
      actions: <Type, Action<Intent>>{
        _VideoSeekForwardIntent: CallbackAction<_VideoSeekForwardIntent>(
          onInvoke: (_) {
            _seekBy(_step);
            return null;
          },
        ),
        _VideoSeekBackIntent: CallbackAction<_VideoSeekBackIntent>(
          onInvoke: (_) {
            _seekBy(-_step);
            return null;
          },
        ),
      },
      child: Semantics(
        container: true,
        slider: true,
        enabled: enabled,
        label: MediaStrings.seekVideo,
        value: _clock(widget.position),
        increasedValue: _clock(_at(progress + _step)),
        decreasedValue: _clock(_at(progress - _step)),
        onIncrease: enabled ? () => _seekBy(_step) : null,
        onDecrease: enabled ? () => _seekBy(-_step) : null,
        child: LayoutBuilder(
          builder: (context, constraints) {
            void seek(Offset local) {
              final cb = widget.onChanged;
              final usable = constraints.maxWidth - 2 * _thumbRadius;
              if (cb == null || usable <= 0) return;
              cb(((local.dx - _thumbRadius) / usable).clamp(0.0, 1.0));
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: enabled ? (d) => seek(d.localPosition) : null,
              onHorizontalDragStart: enabled ? (d) => seek(d.localPosition) : null,
              onHorizontalDragUpdate: enabled ? (d) => seek(d.localPosition) : null,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(YapRadius.sm),
                  border: Border.all(
                    color: _focused ? widget.activeColor : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: SizedBox(
                  height: YapSpace.tapTarget,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: _ScrubberPainter(
                      progress: progress.clamp(0.0, 1.0),
                      activeColor: widget.activeColor,
                      inactiveColor: widget.inactiveColor,
                      thumbRadius: _thumbRadius,
                      focused: _focused,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ScrubberPainter extends CustomPainter {
  _ScrubberPainter({
    required this.progress,
    required this.activeColor,
    required this.inactiveColor,
    required this.thumbRadius,
    required this.focused,
  });

  final double progress;
  final Color activeColor;
  final Color inactiveColor;
  final double thumbRadius;
  final bool focused;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final left = thumbRadius;
    final right = (size.width - thumbRadius).clamp(left, size.width);
    final trackW = right - left;
    final thumbX = left + trackW * progress;
    final trackPaint = Paint()
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;

    trackPaint.color = inactiveColor;
    canvas.drawLine(Offset(left, cy), Offset(right, cy), trackPaint);

    if (thumbX > left) {
      trackPaint.color = activeColor;
      canvas.drawLine(Offset(left, cy), Offset(thumbX, cy), trackPaint);
    }

    if (focused) {
      canvas.drawCircle(
        Offset(thumbX, cy),
        thumbRadius + 6,
        Paint()..color = activeColor.withValues(alpha: 0.24),
      );
    }
    canvas.drawCircle(Offset(thumbX, cy), thumbRadius, Paint()..color = activeColor);
  }

  @override
  bool shouldRepaint(_ScrubberPainter old) =>
      old.progress != progress ||
      old.activeColor != activeColor ||
      old.inactiveColor != inactiveColor ||
      old.thumbRadius != thumbRadius ||
      old.focused != focused;
}

class _VideoSeekForwardIntent extends Intent {
  const _VideoSeekForwardIntent();
}

class _VideoSeekBackIntent extends Intent {
  const _VideoSeekBackIntent();
}

String _clock(Duration d) {
  final s = d.inSeconds;
  final m = s ~/ 60, r = s % 60;
  return '$m:${r.toString().padLeft(2, '0')}';
}
