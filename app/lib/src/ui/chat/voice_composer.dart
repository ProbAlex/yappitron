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
  bool _stopAfterStart = false;
  bool _cancelAfterStart = false;
  bool _previewPlaying = false;
  final _levels = <double>[];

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
        event.buttons != kPrimaryButton) {
      return;
    }
    _pointer = event.pointer;
    _origin = event.position;
    _hold = Timer(_holdDelay, () => _start(locked: false));
  }

  void _pointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer || _origin == null || _locked) return;
    final movement = event.position - _origin!;
    if (movement.dx < -_slideDistance) {
      _hold?.cancel();
      _pointer = null;
      if (_state == _Recording.starting) {
        _cancelAfterStart = true;
      } else if (_state == _Recording.recording) {
        unawaited(_finish(cancel: true));
      }
    } else if (movement.dy < -_slideDistance && _state != _Recording.idle) {
      setState(() => _locked = true);
      Haptics.tick();
    }
  }

  void _pointerUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    _hold?.cancel();
    if (_locked || _state == _Recording.idle) return;
    final cancel = event is PointerCancelEvent;
    if (_state == _Recording.starting) {
      _stopAfterStart = !cancel;
      _cancelAfterStart = cancel;
    } else if (_state == _Recording.recording) {
      unawaited(_finish(cancel: cancel, send: !cancel));
    }
  }

  Future<void> _start({required bool locked}) async {
    if (!widget.enabled || _state != _Recording.idle) return;
    final recorder = widget.recorderFactory();
    _recorder = recorder;
    _locked = locked;
    _stopAfterStart = false;
    _cancelAfterStart = false;
    _levels.clear();
    setState(() => _state = _Recording.starting);
    try {
      await recorder.start();
      if (!mounted) {
        await recorder.dispose();
        return;
      }
      if (_cancelAfterStart || !widget.enabled) {
        await _finish(cancel: true);
        return;
      }
      setState(() => _state = _Recording.recording);
      Haptics.tick();
      _levelsSub = recorder.levels.listen((level) {
        if (!mounted || _state != _Recording.recording) return;
        setState(() {
          _levels.add(level);
          if (_levels.length > 64) _levels.removeAt(0);
        });
      });
      _limit = Timer(const Duration(milliseconds: maxVoiceMs), () {
        unawaited(_finish(send: !_locked));
      });
      _clock = Timer.periodic(const Duration(milliseconds: 100), (_) {
        if (!mounted) return;
        if (recorder.elapsed.inMilliseconds >= maxVoiceMs) {
          unawaited(_finish(send: !_locked));
        } else {
          setState(() {});
        }
      });
      if (_stopAfterStart) await _finish(send: !_locked);
    } catch (error) {
      unawaited(recorder.dispose().catchError((Object _) {}));
      _recorder = null;
      if (mounted) {
        setState(() => _state = _Recording.idle);
        _toast(error is VoiceError ? error.message : VoiceStrings.recordFailed);
      }
    }
  }

  Future<void> _finish({bool cancel = false, bool send = false}) async {
    final recorder = _recorder;
    if (recorder == null || _state == _Recording.stopping) return;
    if (mounted) setState(() => _state = _Recording.stopping);
    _clock?.cancel();
    _limit?.cancel();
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
        setState(() => _state = _Recording.idle);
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
      });
      if (send) await _send();
    } catch (_) {
      unawaited(recorder.dispose().catchError((Object _) {}));
      _recorder = null;
      if (mounted) {
        setState(() => _state = _Recording.idle);
        _toast(VoiceStrings.recordFailed);
      }
    }
  }

  Future<void> _pauseOrResume() async {
    final recorder = _recorder;
    if (recorder == null) return;
    try {
      if (_state == _Recording.paused) {
        await recorder.resume();
        if (mounted) setState(() => _state = _Recording.recording);
      } else if (_state == _Recording.recording) {
        await recorder.pause();
        if (mounted) setState(() => _state = _Recording.paused);
      }
    } catch (_) {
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
      });
    }
  }

  Future<void> _send() async {
    final clip = _clip;
    if (clip == null || _state != _Recording.review || !widget.enabled) return;
    setState(() => _state = _Recording.sending);
    await _clearPreview();
    try {
      await widget.onSend(clip);
      if (mounted) {
        setState(() {
          _clip = null;
          _state = _Recording.idle;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _state = _Recording.review);
        _toast(error is ApiException ? error.message : VoiceStrings.sendFailed);
      }
    }
  }

  @override
  void didUpdateWidget(VoiceComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled) {
      _hold?.cancel();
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
    unawaited(_levelsSub?.cancel());
    unawaited(_clearPreview());
    // A permission request can still be pending. _start disposes it once it resolves.
    if (_state != _Recording.starting) unawaited(_recorder?.dispose().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.yap;
    final recording = _state == _Recording.recording;
    final paused = _state == _Recording.paused;
    final review = _state == _Recording.review;
    final clip = _clip;
    final elapsed = clip == null
        ? _recorder?.elapsed ?? Duration.zero
        : Duration(milliseconds: clip.durationMs);
    final microphone = Listener(
      onPointerDown: _pointerDown,
      child: IconButton(
        tooltip: VoiceStrings.record,
        onPressed: widget.enabled ? () => _start(locked: true) : null,
        icon: const Icon(Icons.mic_none_rounded),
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
        padding: const EdgeInsets.all(YapSpace.sm),
        decoration: BoxDecoration(
          color: colors.surfaceRaised,
          borderRadius: BorderRadius.circular(YapRadius.lg),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                LiveGlow(
                  active: recording,
                  child: Icon(
                    review ? Icons.graphic_eq : Icons.mic,
                    color: recording ? colors.danger : colors.accent,
                  ),
                ),
                const SizedBox(width: YapSpace.sm),
                Expanded(
                  child: VoiceWaveform(
                    levels: clip == null
                        ? [
                            ...List<double>.filled(64 - _levels.length, 0),
                            ..._levels,
                          ]
                        : clip.peaks.map((p) => p / 255).toList(),
                    color: colors.textMuted,
                    playedColor: colors.accent,
                    progress: 1,
                  ),
                ),
                const SizedBox(width: YapSpace.sm),
                Text(
                  voiceTime(elapsed),
                  semanticsLabel: VoiceStrings.elapsed(voiceTime(elapsed)),
                ),
              ],
            ),
            if (!_locked && !review)
              Padding(
                padding: const EdgeInsets.all(YapSpace.xs),
                child: Text(
                  VoiceStrings.slideHelp,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelMedium,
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
                      tooltip: VoiceStrings.stop,
                      icon: const Icon(Icons.stop_circle_outlined),
                      onPressed: () => _finish(),
                    ),
                  IconButton(
                    tooltip: VoiceStrings.send,
                    icon: Icon(Icons.send, color: colors.accent),
                    onPressed: !widget.enabled
                        ? null
                        : review
                        ? _send
                        : () => _finish(send: true),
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
