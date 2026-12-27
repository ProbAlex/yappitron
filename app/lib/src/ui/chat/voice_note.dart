import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/voice_player.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../attachments.dart';
import '../strings/voice.dart';
import '../strings/media.dart';
import '../theme/theme.dart';
import 'voice_playback.dart';
import 'voice_waveform.dart';

/// The encrypted voice attachment, with a waveform and one playback session for the whole chat.
class VoiceNote extends StatefulWidget {
  const VoiceNote({
    super.key,
    required this.app,
    required this.conversationId,
    required this.message,
    required this.attachment,
    required this.width,
  });
  final YapApp app;
  final String conversationId;
  final ChatMessage message;
  final Attachment attachment;
  final double width;

  @override
  State<VoiceNote> createState() => _VoiceNoteState();
}

class _VoiceNoteState extends State<VoiceNote> {
  static final List<double> _defaultLevels = List<double>.filled(64, 0.18);

  bool _downloaded = false;
  bool _loading = false;
  bool _failed = false;
  VoicePlayback? _ownPlayback;
  VoicePlayback? _subscribed;
  bool _wasActive = false;
  double _lastRate = 1;
  bool _lastPlayed = false;
  List<double> _levels = _defaultLevels;

  void _syncLevels() {
    final peaks = widget.attachment.peaks;
    _levels = (peaks == null || peaks.isEmpty)
        ? _defaultLevels
        : List<double>.generate(
            peaks.length,
            (i) => peaks[i] / 255.0,
            growable: false,
          );
  }

  @override
  void initState() {
    super.initState();
    _syncLevels();
    if (widget.app.device.autoDownloadVoice) unawaited(_download());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bindPlayback(_playback(context));
  }

  @override
  void didUpdateWidget(VoiceNote oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.id != widget.attachment.id ||
        !listEquals(oldWidget.attachment.peaks, widget.attachment.peaks)) {
      _syncLevels();
    }
    if (oldWidget.attachment.id != widget.attachment.id) {
      _downloaded = false;
      _loading = false;
      _failed = false;
      if (widget.app.device.autoDownloadVoice) unawaited(_download());
    }
    if (oldWidget.attachment.id != widget.attachment.id ||
        oldWidget.message.seq != widget.message.seq ||
        oldWidget.conversationId != widget.conversationId) {
      final playback = _subscribed;
      if (playback != null) _syncSnapshot(playback);
    }
  }

  void _bindPlayback(VoicePlayback playback) {
    if (identical(_subscribed, playback)) return;
    _subscribed?.removeListener(_onPlaybackChanged);
    _subscribed = playback;
    _syncSnapshot(playback);
    playback.addListener(_onPlaybackChanged);
  }

  void _syncSnapshot(VoicePlayback playback) {
    _wasActive = playback.active(widget.message, widget.attachment);
    _lastRate = playback.rate;
    _lastPlayed =
        widget.message.mine ||
        widget.app.isPlayed(widget.conversationId, widget.message.seq);
  }

  void _onPlaybackChanged() {
    final playback = _subscribed;
    if (!mounted || playback == null) return;
    final nowActive = playback.active(widget.message, widget.attachment);
    final nowRate = playback.rate;
    final nowPlayed =
        widget.message.mine ||
        widget.app.isPlayed(widget.conversationId, widget.message.seq);
    // Inactive notes ignore position/state ticks from other notes and only rebuild when their own
    // active status, playback speed label, or played indicator changes.
    final needsRebuild =
        nowActive ||
        _wasActive ||
        nowRate != _lastRate ||
        nowPlayed != _lastPlayed;
    _wasActive = nowActive;
    _lastRate = nowRate;
    _lastPlayed = nowPlayed;
    if (needsRebuild) setState(() {});
  }

  Future<void> _download() async {
    if (_loading || _downloaded) return;
    final attachment = widget.attachment;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      await widget.app.loadVoice(attachment);
      if (mounted && widget.attachment.id == attachment.id) {
        setState(() => _downloaded = true);
      }
    } catch (_) {
      if (mounted && widget.attachment.id == attachment.id) {
        setState(() => _failed = true);
      }
    } finally {
      if (mounted && widget.attachment.id == attachment.id) {
        setState(() => _loading = false);
      }
    }
  }

  VoicePlayback _playback(BuildContext context) =>
      VoicePlaybackScope.maybeOf(context) ??
      (_ownPlayback ??= VoicePlayback(widget.app, widget.conversationId));

  @override
  void dispose() {
    _subscribed?.removeListener(_onPlaybackChanged);
    _subscribed = null;
    _ownPlayback?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playback = _subscribed ?? _playback(context);
    _syncSnapshot(playback);
    final c = context.yap;
    final a = widget.attachment;
    final m = widget.message;
    final active = playback.active(m, a);
    final state = active ? playback.state : PlayerState.idle;
    final playing = state == PlayerState.playing;
    final downloading = state == PlayerState.loading || _loading;
    final failed =
        (active && playback.downloadFailed) ||
        (_failed && state == PlayerState.idle);
    final unsupported =
        !VoicePlayer.canPlay(a.mime) ||
        state == PlayerState.unsupported ||
        (state == PlayerState.error && !failed);
    final duration = active && playback.duration > Duration.zero
        ? playback.duration
        : Duration(milliseconds: a.durationMs ?? 0);
    final position = active ? playback.position : Duration.zero;
    final progress = duration == Duration.zero
        ? 0.0
        : (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
    final unplayed = !(m.mine || widget.app.isPlayed(widget.conversationId, m.seq));
    final ink = m.mine ? c.onBubbleMine : c.text;
    final muted = ink.withValues(alpha: 0.65);
    final canScrub = !unsupported && !downloading && duration > Duration.zero;
    return Semantics(
      container: true,
      label: VoiceStrings.summary,
      child: Container(
        width: widget.width,
        padding: const EdgeInsets.all(YapSpace.sm),
        decoration: BoxDecoration(
          color: m.mine ? null : c.surfaceRaised,
          gradient: m.mine ? c.bubbleGradient : null,
          borderRadius: BorderRadius.circular(YapRadius.bubble),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (downloading && !playing)
                  SizedBox(
                    width: YapSpace.tapTarget,
                    height: YapSpace.tapTarget,
                    child: Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: ink,
                        ),
                      ),
                    ),
                  )
                else
                  IconButton(
                    tooltip: failed
                        ? VoiceStrings.retry
                        : unsupported
                        ? MediaStrings.saveFile
                        : playing
                        ? VoiceStrings.pause
                        : !_downloaded &&
                              !active &&
                              !widget.app.device.autoDownloadVoice
                        ? VoiceStrings.download
                        : VoiceStrings.play,
                    color: ink,
                    icon: Icon(
                      unsupported
                          ? Icons.download_outlined
                          : failed
                          ? Icons.refresh
                          : playing
                          ? Icons.pause_circle_filled
                          : Icons.play_circle_fill,
                      size: 32,
                    ),
                    onPressed: unsupported
                        ? () => saveAttachment(context, widget.app, a)
                        : () async {
                            if (failed) {
                              await _download();
                              if (!mounted ||
                                  widget.attachment.id != a.id ||
                                  _failed) {
                                return;
                              }
                            }
                            if (mounted) await playback.toggle(m, a);
                          },
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        height: YapSpace.tapTarget,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            VoiceWaveform(
                              levels: _levels,
                              color: muted,
                              playedColor: ink,
                              progress: progress,
                            ),
                            if (canScrub)
                              Positioned.fill(
                                child: _VoiceScrubber(
                                  progress: progress,
                                  position: active ? position : Duration.zero,
                                  duration: duration,
                                  focusColor: m.mine ? c.onBubbleMine : c.accent,
                                  onChanged: (value) {
                                    if (active && !failed) {
                                      unawaited(playback.seek(value));
                                    } else {
                                      unawaited(
                                        playback.play(m, a, seekTo: value),
                                      );
                                    }
                                  },
                                ),
                              ),
                          ],
                        ),
                      ),
                      Wrap(
                        spacing: YapSpace.sm,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            voiceTime(
                              active && playing ? position : duration,
                            ),
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(color: ink),
                          ),
                          if (unplayed)
                            Semantics(
                              label: VoiceStrings.unplayed,
                              child: Icon(
                                Icons.circle,
                                size: 8,
                                color: m.mine ? ink : c.accent,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (!unsupported && !failed)
                  TextButton(
                    onPressed: playback.changeRate,
                    style: TextButton.styleFrom(
                      foregroundColor: ink,
                      minimumSize: const Size(48, 48),
                      padding: EdgeInsets.zero,
                    ),
                    child: Text(VoiceStrings.speed(playback.rate)),
                  ),
              ],
            ),
            if (failed || unsupported)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: YapSpace.sm,
                ),
                child: Text(
                  failed
                      ? VoiceStrings.downloadFailed
                      : VoiceStrings.cannotPlay,
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: ink),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A transparent scrub handle laid over the waveform.
///
/// This is deliberately not a Material [Slider]. A Material slider always puts an
/// `OverlayPortal` in the overlay for its value indicator, and on Flutter web that
/// portal's semantics node covers the whole viewport and intercepts pointer events,
/// which makes the play button beside the waveform unclickable when semantics are on.
/// This handle keeps the slider role, value and increase/decrease actions for screen
/// readers, and mouse, touch and keyboard scrubbing, without that overlay.
class _VoiceScrubber extends StatefulWidget {
  const _VoiceScrubber({
    required this.progress,
    required this.position,
    required this.duration,
    required this.focusColor,
    required this.onChanged,
  });

  final double progress;
  final Duration position;
  final Duration duration;
  final Color focusColor;
  final ValueChanged<double> onChanged;

  static const double _step = 0.05;

  @override
  State<_VoiceScrubber> createState() => _VoiceScrubberState();
}

class _VoiceScrubberState extends State<_VoiceScrubber> {
  bool _focusHighlight = false;

  Duration _at(double fraction) => Duration(
    milliseconds:
        (widget.duration.inMilliseconds * fraction.clamp(0.0, 1.0)).round(),
  );

  void _seekBy(double delta) =>
      widget.onChanged((widget.progress + delta).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    return FocusableActionDetector(
      onShowFocusHighlight: (show) {
        if (_focusHighlight != show) {
          setState(() => _focusHighlight = show);
        }
      },
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.arrowRight): _SeekForwardIntent(),
        SingleActivator(LogicalKeyboardKey.arrowUp): _SeekForwardIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft): _SeekBackIntent(),
        SingleActivator(LogicalKeyboardKey.arrowDown): _SeekBackIntent(),
      },
      actions: <Type, Action<Intent>>{
        _SeekForwardIntent: CallbackAction<_SeekForwardIntent>(
          onInvoke: (_) {
            _seekBy(_VoiceScrubber._step);
            return null;
          },
        ),
        _SeekBackIntent: CallbackAction<_SeekBackIntent>(
          onInvoke: (_) {
            _seekBy(-_VoiceScrubber._step);
            return null;
          },
        ),
      },
      child: Semantics(
        container: true,
        slider: true,
        label: VoiceStrings.scrub,
        value: voiceTime(widget.position),
        increasedValue: voiceTime(_at(widget.progress + _VoiceScrubber._step)),
        decreasedValue: voiceTime(_at(widget.progress - _VoiceScrubber._step)),
        onIncrease: () => _seekBy(_VoiceScrubber._step),
        onDecrease: () => _seekBy(-_VoiceScrubber._step),
        child: DecoratedBox(
          decoration: _focusHighlight
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(YapRadius.sm),
                  border: Border.all(color: widget.focusColor, width: 2),
                )
              : const BoxDecoration(),
          child: LayoutBuilder(
            builder: (context, constraints) {
              void seek(Offset local) {
                final width = constraints.maxWidth;
                if (width <= 0) return;
                widget.onChanged((local.dx / width).clamp(0.0, 1.0));
              }

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (details) => seek(details.localPosition),
                onHorizontalDragStart: (details) => seek(details.localPosition),
                onHorizontalDragUpdate: (details) => seek(details.localPosition),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SeekForwardIntent extends Intent {
  const _SeekForwardIntent();
}

class _SeekBackIntent extends Intent {
  const _SeekBackIntent();
}
