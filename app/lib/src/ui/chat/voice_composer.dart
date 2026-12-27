import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../audio/voice_limits.dart';
import '../../audio/voice_player.dart';
import '../../audio/voice_player_factory.dart';
import '../../audio/voice_recorder.dart';
import '../../audio/voice_recorder_factory.dart';
import '../strings/voice.dart';
import '../theme/glow_send_button.dart';
import '../theme/haptics.dart';
import '../theme/live_glow.dart';
import '../theme/theme.dart';
import 'voice_waveform.dart';

enum _Recording { idle, starting, recording, paused, stopping, review, sending }

/// Keeps the held pointer alive while replacing the text composer with recording controls.
class VoiceComposer extends StatefulWidget {
  const VoiceComposer({
    super.key,
    required this.enabled,
    required this.builder,
    required this.onSend,
    this.recorderFactory = createVoiceRecorder,
    this.playerFactory = createVoicePlayer,
  });
  final bool enabled;
  final Widget Function(BuildContext context, Widget microphone) builder;
  final Future<void> Function(VoiceClip clip) onSend;
  final VoiceRecorder Function() recorderFactory;
  final VoicePlayer Function() playerFactory;

  @override
  State<VoiceComposer> createState() => _VoiceComposerState();
}

class _VoiceComposerState extends State<VoiceComposer> {
  static const _holdDelay = Duration(milliseconds: 250);
  static const _slideDistance = 64.0;
  _Recording _state = _Recording.idle;
  VoiceRecorder? _recorder;
  VoiceClip? _clip;
  VoicePlayer? _preview;
  StreamSubscription<double>? _levelsSub;
  StreamSubscription<PlayerState>? _previewSub;
  Timer? _hold, _clock, _limit;
  int? _pointer;
  Offset? _origin;
  bool _locked = false;
  bool _cancelPending = false;
  bool _stopAfterStart = false;
  bool _cancelAfterStart = false;
  bool _keyboardStart = false;
  bool _previewPlaying = false;
  final _stopFocus = FocusNode(debugLabel: 'Voice stop');
  final ValueNotifier<List<double>> _levels = ValueNotifier<List<double>>(
    const <double>[],
  );
  final ValueNotifier<Duration> _elapsed = ValueNotifier<Duration>(
    Duration.zero,
  );

  void _armLimit(VoiceRecorder recorder) {
    _limit?.cancel();
    final remainingMs = maxVoiceMs - recorder.elapsed.inMilliseconds;
    if (remainingMs <= 0) {
      unawaited(_finish(send: !_locked));
      return;
    }
    _limit = Timer(Duration(milliseconds: remainingMs), () {
      if (mounted && _recorder == recorder && _state == _Recording.recording) {
        unawaited(_finish(send: !_locked));
      }
    });
  }

  void _toast(String text) {
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(text)));
    }
  }

  void _pointerDown(PointerDownEvent event) {
    if (!widget.enabled ||
        _state != _Recording.idle ||
        _pointer != null ||
        (event.kind == PointerDeviceKind.mouse &&
            event.buttons != kPrimaryButton)) {
      return;
    }
    _pointer = event.pointer;
    _origin = event.position;
    _hold?.cancel();
    _hold = Timer(_holdDelay, () {
      _hold = null;
      unawaited(_start(locked: false));
    });
  }

  void _pointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer || _origin == null || _locked) return;
    if (_state == _Recording.idle ||
        _state == _Recording.stopping ||
        _state == _Recording.review ||
        _state == _Recording.sending) {
      return;
    }
    final movement = event.position - _origin!;
    final cancel = movement.dx < -_slideDistance;
    if (movement.dy < -_slideDistance && !cancel) {
      _cancelPending = false;
      setState(() => _locked = true);
      Haptics.tick();
      return;
    }
    if (cancel != _cancelPending) {
      setState(() => _cancelPending = cancel);
    }
  }

  void _pointerUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    final cancelPending = _cancelPending;
    _pointer = null;
    _origin = null;
    _hold?.cancel();
    _hold = null;
    if (_locked) return;
    if (_state == _Recording.idle) {
      if (cancelPending && mounted) {
        setState(() => _cancelPending = false);
      }
      return;
    }
    final cancelled = event is PointerCancelEvent || cancelPending;
    if (_cancelPending && mounted) {
      setState(() => _cancelPending = false);
    } else {
      _cancelPending = false;
    }
    if (_state == _Recording.starting) {
      _stopAfterStart = !cancelled;
      _cancelAfterStart = cancelled;
    } else if (_state == _Recording.recording ||
        _state == _Recording.paused) {
      unawaited(_finish(cancel: cancelled, send: !cancelled));
    }
  }

  /// Enter, Space or a screen reader action. The mic starts hands-free and stops
  /// into review, where Send is shown.
  void _toggleHandsFree() {
    if (!widget.enabled) return;
    if (_state == _Recording.idle) {
      _keyboardStart = true;
      unawaited(_start(locked: true));
    } else if (_state == _Recording.starting) {
      _cancelAfterStart = false;
      _stopAfterStart = true;
    } else if (_state == _Recording.recording ||
        _state == _Recording.paused) {
      unawaited(_finish());
    }
  }

  Future<void> _start({required bool locked}) async {
    if (!widget.enabled || _state != _Recording.idle) return;
    final keyboardStart = _keyboardStart;
    _keyboardStart = false;
    final recorder = widget.recorderFactory();
    _recorder = recorder;
    _locked = locked;
    _cancelPending = false;
    _stopAfterStart = false;
    _cancelAfterStart = false;
    _levels.value = const <double>[];
    _elapsed.value = Duration.zero;
    setState(() => _state = _Recording.starting);
    final startedAt = DateTime.now();
    try {
      await recorder.start();
      if (!mounted) {
        if (_recorder == recorder) _recorder = null;
        await recorder.dispose();
        return;
      }
      if (_cancelAfterStart || !widget.enabled) {
        await _finish(cancel: true);
        return;
      }
      if (_stopAfterStart &&
          DateTime.now().difference(startedAt) >
              const Duration(milliseconds: 500)) {
        await _finish(cancel: true);
        return;
      }
      setState(() => _state = _Recording.recording);
      Haptics.tick();
      if (keyboardStart && _locked) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _locked &&
              (_state == _Recording.recording ||
                  _state == _Recording.paused)) {
            _stopFocus.requestFocus();
          }
        });
      }
      _levelsSub = recorder.levels.listen((level) {
        if (!mounted || _state != _Recording.recording) return;
        final prev = _levels.value;
        _levels.value = prev.length >= 64
            ? [...prev.sublist(prev.length - 63), level]
            : [...prev, level];
      });
      _armLimit(recorder);
      _clock = Timer.periodic(const Duration(milliseconds: 100), (_) {
        if (!mounted || _state != _Recording.recording) return;
        final elapsed = recorder.elapsed;
        if (elapsed.inMilliseconds >= maxVoiceMs) {
          unawaited(_finish(send: !_locked));
        } else if (elapsed.inSeconds != _elapsed.value.inSeconds) {
          _elapsed.value = elapsed;
        }
      });
      if (_stopAfterStart) await _finish(send: !_locked);
    } catch (error) {
      unawaited(recorder.dispose().catchError((Object _) {}));
      _recorder = null;
      _keyboardStart = false;
      if (mounted) {
        setState(() {
          _state = _Recording.idle;
          _locked = false;
          _cancelPending = false;
        });
        _toast(error is VoiceError ? error.message : VoiceStrings.recordFailed);
      }
    }
  }

  Future<void> _finish({bool cancel = false, bool send = false}) async {
    final recorder = _recorder;
    if (recorder == null || _state == _Recording.stopping) return;
    if (mounted) {
      setState(() {
        _state = _Recording.stopping;
        _cancelPending = false;
      });
    } else {
      _cancelPending = false;
    }
    _clock?.cancel();
    _clock = null;
    _limit?.cancel();
    _limit = null;
    unawaited(_levelsSub?.cancel());
    _levelsSub = null;
    try {
      if (cancel) await recorder.cancel();
      final clip = cancel ? null : await recorder.stop();
      unawaited(recorder.dispose().catchError((Object _) {}));
      _recorder = null;
      if (!mounted) return;
      if (clip == null ||
          clip.durationMs < minVoiceMs ||
          clip.bytes.isEmpty ||
          clip.bytes.length > maxVoiceBytes) {
        setState(() {
          _state = _Recording.idle;
          _clip = null;
          _locked = false;
          _cancelPending = false;
        });
        if (!cancel) {
          _toast(
            clip != null && clip.bytes.length > maxVoiceBytes
                ? VoiceStrings.tooBig
                : VoiceStrings.tooShort,
          );
        }
        return;
      }
      setState(() {
        _clip = clip;
        _state = _Recording.review;
        _locked = false;
        _cancelPending = false;
      });
      if (send) await _send();
    } catch (_) {
      unawaited(recorder.dispose().catchError((Object _) {}));
      _recorder = null;
      if (mounted) {
        setState(() {
          _state = _Recording.idle;
          _clip = null;
          _locked = false;
          _cancelPending = false;
        });
        _toast(VoiceStrings.recordFailed);
      }
    }
  }

  Future<void> _pauseOrResume() async {
    final recorder = _recorder;
    if (recorder == null) return;
    final resuming = _state == _Recording.paused;
    if (!resuming && _state != _Recording.recording) return;
    try {
      if (resuming) {
        await recorder.resume();
        if (!mounted || _recorder != recorder || _state != _Recording.paused) {
          return;
        }
        _elapsed.value = recorder.elapsed;
        setState(() => _state = _Recording.recording);
        _armLimit(recorder);
      } else {
        await recorder.pause();
        if (!mounted ||
            _recorder != recorder ||
            _state != _Recording.recording) {
          return;
        }
        _limit?.cancel();
        _limit = null;
        _elapsed.value = recorder.elapsed;
        setState(() => _state = _Recording.paused);
      }
    } catch (_) {
      // A stop, discard or dispose may have taken the recorder while pausing.
      if (!mounted ||
          _recorder != recorder ||
          (_state != _Recording.recording && _state != _Recording.paused)) {
        return;
      }
      _toast(VoiceStrings.recordFailed);
      await _finish(cancel: true);
    }
  }

  Future<void> _clearPreview() async {
    final player = _preview;
    _preview = null;
    unawaited(_previewSub?.cancel());
    _previewSub = null;
    unawaited(player?.dispose().catchError((Object _) {}));
    _previewPlaying = false;
  }

  Future<void> _listenBack() async {
    final clip = _clip;
    if (clip == null) return;
    try {
      var player = _preview;
      if (player == null) {
        player = widget.playerFactory();
        _preview = player;
        _previewSub = player.states.listen((state) {
          if (mounted) {
            setState(() => _previewPlaying = state == PlayerState.playing);
          }
          if (state == PlayerState.unsupported || state == PlayerState.error) {
            _toast(VoiceStrings.cannotPlay);
          }
        });
        await player.load(
          clip.bytes,
          clip.mime,
          knownDuration: Duration(milliseconds: clip.durationMs),
        );
      }
      if (!mounted || _preview != player) return;
      if (player.state == PlayerState.playing) {
        await player.pause();
      } else {
        if (player.state == PlayerState.ended) await player.seek(Duration.zero);
        await player.play();
      }
    } catch (_) {
      _toast(VoiceStrings.cannotPlay);
    }
  }

  Future<void> _discard() async {
    await _clearPreview();
    if (mounted) {
      setState(() {
        _clip = null;
        _state = _Recording.idle;
        _locked = false;
        _cancelPending = false;
      });
    }
  }

  Future<void> _send() async {
    final clip = _clip;
    if (clip == null || _state != _Recording.review || !widget.enabled) return;
    setState(() {
      _state = _Recording.sending;
      _cancelPending = false;
    });
    await _clearPreview();
    try {
      await widget.onSend(clip);
      if (mounted) {
        setState(() {
          _clip = null;
          _state = _Recording.idle;
          _locked = false;
          _cancelPending = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _state = _Recording.review;
          _cancelPending = false;
        });
        _toast(error is ApiException ? error.message : VoiceStrings.sendFailed);
      }
    }
  }

  @override
  void didUpdateWidget(VoiceComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled) {
      _hold?.cancel();
      _hold = null;
      _pointer = null;
      _origin = null;
      _keyboardStart = false;
      _cancelPending = false;
      if (_state == _Recording.starting) {
        _cancelAfterStart = true;
      } else if (_state == _Recording.recording ||
          _state == _Recording.paused) {
        unawaited(_finish(cancel: true));
      }
    }
  }

  @override
  void dispose() {
    _hold?.cancel();
    _clock?.cancel();
    _limit?.cancel();
    _stopFocus.dispose();
    _levels.dispose();
    _elapsed.dispose();
    unawaited(_levelsSub?.cancel());
    unawaited(_clearPreview());
    // A pending start or finish owns the recorder and disposes it when it resolves.
    if (_state != _Recording.starting && _state != _Recording.stopping) {
      final recorder = _recorder;
      _recorder = null;
      if (recorder != null) {
        unawaited(recorder.dispose().catchError((Object _) {}));
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final recording = _state == _Recording.recording;
    final paused = _state == _Recording.paused;
    final review = _state == _Recording.review;
    final cancelPending = _cancelPending && !_locked && !review;
    final clip = _clip;
    final microphone = Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _pointerDown,
      child: _MicButton(
        enabled: widget.enabled,
        onActivate: _toggleHandsFree,
      ),
    );
    final Widget body;
    if (_state == _Recording.idle) {
      body = widget.builder(context, microphone);
    } else if (_state == _Recording.starting ||
        _state == _Recording.stopping ||
        _state == _Recording.sending) {
      body = Semantics(
        liveRegion: true,
        child: Padding(
          padding: const EdgeInsets.all(YapSpace.md),
          child: Row(
            children: [
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: YapSpace.md),
              Expanded(
                child: Text(
                  _state == _Recording.sending
                      ? VoiceStrings.sending
                      : _state == _Recording.starting
                      ? VoiceStrings.starting
                      : VoiceStrings.finishing,
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      body = Container(
        padding: const EdgeInsets.fromLTRB(
          YapSpace.sm,
          YapSpace.sm,
          YapSpace.sm,
          YapSpace.md,
        ),
        decoration: BoxDecoration(
          color: cancelPending
              ? colors.danger.withValues(alpha: 0.12)
              : colors.surfaceRaised,
          borderRadius: BorderRadius.circular(YapRadius.lg),
          border: Border.all(
            color: cancelPending ? colors.danger : colors.divider,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                LiveGlow(
                  active: recording,
                  color: cancelPending ? colors.danger : null,
                  child: Icon(
                    cancelPending
                        ? Icons.delete_outline
                        : review
                        ? Icons.graphic_eq
                        : Icons.mic,
                    color: cancelPending || recording
                        ? colors.danger
                        : colors.accent,
                  ),
                ),
                const SizedBox(width: YapSpace.sm),
                Expanded(
                  child: RepaintBoundary(
                    child: clip != null
                        ? VoiceWaveform(
                            levels: clip.peaks.map((p) => p / 255).toList(),
                            color: cancelPending
                                ? colors.danger
                                : colors.textMuted,
                            playedColor: cancelPending
                                ? colors.danger
                                : colors.accent,
                            progress: 1,
                          )
                        : ValueListenableBuilder<List<double>>(
                            valueListenable: _levels,
                            builder: (context, levels, _) => VoiceWaveform(
                              levels: [
                                ...List<double>.filled(64 - levels.length, 0),
                                ...levels,
                              ],
                              color: cancelPending
                                  ? colors.danger
                                  : colors.textMuted,
                              playedColor: cancelPending
                                  ? colors.danger
                                  : colors.accent,
                              progress: 1,
                            ),
                          ),
                  ),
                ),
                const SizedBox(width: YapSpace.sm),
                if (clip != null)
                  Text(
                    voiceTime(Duration(milliseconds: clip.durationMs)),
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                    semanticsLabel: VoiceStrings.elapsed(
                      voiceTime(Duration(milliseconds: clip.durationMs)),
                    ),
                  )
                else
                  ValueListenableBuilder<Duration>(
                    valueListenable: _elapsed,
                    builder: (context, elapsed, _) {
                      final formatted = voiceTime(elapsed);
                      return Text(
                        formatted,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                        semanticsLabel: VoiceStrings.elapsed(formatted),
                      );
                    },
                  ),
              ],
            ),
            if (!_locked && !review)
              Padding(
                padding: const EdgeInsets.all(YapSpace.xs),
                child: Semantics(
                  liveRegion: cancelPending,
                  child: Text(
                    cancelPending
                        ? VoiceStrings.releaseToCancel
                        : VoiceStrings.slideHelp,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: cancelPending ? colors.danger : null,
                      fontWeight: cancelPending ? FontWeight.w600 : null,
                    ),
                  ),
                ),
              )
            else
              Wrap(
                alignment: WrapAlignment.spaceEvenly,
                children: [
                  IconButton(
                    tooltip: VoiceStrings.discard,
                    icon: Icon(Icons.delete_outline, color: colors.danger),
                    onPressed: review ? _discard : () => _finish(cancel: true),
                  ),
                  if (!review && _recorder?.canPause == true)
                    IconButton(
                      tooltip: paused
                          ? VoiceStrings.resume
                          : VoiceStrings.pauseRecording,
                      icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                      onPressed: _pauseOrResume,
                    ),
                  if (review)
                    IconButton(
                      tooltip: _previewPlaying
                          ? VoiceStrings.pause
                          : VoiceStrings.listenBack,
                      icon: Icon(
                        _previewPlaying ? Icons.pause : Icons.play_arrow,
                      ),
                      onPressed: _listenBack,
                    )
                  else
                    IconButton(
                      focusNode: _stopFocus,
                      tooltip: VoiceStrings.stop,
                      icon: const Icon(Icons.stop_circle_outlined),
                      onPressed: () => _finish(),
                    ),
                  Tooltip(
                    message: VoiceStrings.send,
                    child: GlowSendButton(
                      icon: Icons.arrow_upward,
                      active: widget.enabled,
                      onPressed: !widget.enabled
                          ? null
                          : review
                          ? _send
                          : () => _finish(send: true),
                    ),
                  ),
                ],
              ),
          ],
        ),
      );
    }
    return Listener(
      onPointerMove: _pointerMove,
      onPointerUp: _pointerUp,
      onPointerCancel: _pointerUp,
      child: body,
    );
  }
}

/// The composer's mic. Holding it is handled by the parent's pointer listeners; this
/// widget adds the keyboard and screen-reader toggle, the tooltip and the focus ring.
class _MicButton extends StatefulWidget {
  const _MicButton({required this.enabled, required this.onActivate});
  final bool enabled;
  final VoidCallback onActivate;

  @override
  State<_MicButton> createState() => _MicButtonState();
}

class _MicButtonState extends State<_MicButton> {
  bool _focusHighlight = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final enabled = widget.enabled;
    final visual = SizedBox(
      width: YapSpace.tapTarget,
      height: YapSpace.tapTarget,
      child: Center(
        child: Container(
          width: YapSpace.tapTarget - YapSpace.sm,
          height: YapSpace.tapTarget - YapSpace.sm,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: colors.surfaceRaised,
            border: _focusHighlight
                ? Border.all(color: colors.accent, width: 2)
                : null,
          ),
          child: Icon(
            Icons.mic_none_rounded,
            color: enabled ? colors.text : colors.textMuted,
            size: 22,
          ),
        ),
      ),
    );
    return FocusableActionDetector(
      enabled: enabled,
      onShowFocusHighlight: (show) {
        if (_focusHighlight != show) {
          setState(() => _focusHighlight = show);
        }
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            if (enabled) widget.onActivate();
            return null;
          },
        ),
      },
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        button: true,
        enabled: enabled,
        label: VoiceStrings.record,
        onTap: enabled ? widget.onActivate : null,
        // The inner node gives the pointer a non-tappable target so Flutter web
        // forwards mouse and touch holds as pointer events instead of turning a
        // quick click into a semantics tap. Screen readers still click the
        // labelled button above it.
        child: Tooltip(
          message: VoiceStrings.record,
          child: Semantics(container: true, child: visual),
        ),
      ),
    );
  }
}
