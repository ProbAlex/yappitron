import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/audio/voice_recorder.dart';
import 'package:yappitron/src/ui/chat/voice_composer.dart';
import 'package:yappitron/src/ui/strings/voice.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

import 'voice_fakes.dart';

void main() {
  Future<void> show(
    WidgetTester tester,
    FakeVoiceRecorder recorder,
    List<VoiceClip> sent, {
    FakeVoicePlayer? player,
    bool enabled = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: yapTheme(Brightness.light),
        home: Scaffold(
          body: Center(
            child: VoiceComposer(
              enabled: enabled,
              recorderFactory: () => recorder,
              playerFactory: () => player ?? FakeVoicePlayer(),
              onSend: (clip) async => sent.add(clip),
              builder: (_, mic) => mic,
            ),
          ),
        ),
      ),
    );
  }

  Future<TestGesture> hold(
    WidgetTester tester, {
    Duration wait = const Duration(milliseconds: 300),
  }) async {
    final gesture = await tester.startGesture(
      tester.getCenter(find.byTooltip(VoiceStrings.record)),
    );
    await tester.pump(wait);
    return gesture;
  }


  Future<void> lockRecording(
    WidgetTester tester,
    FakeVoiceRecorder recorder, {
    Duration recorded = const Duration(seconds: 2),
  }) async {
    final gesture = await hold(tester);
    recorder.advance(recorded);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump();
    await gesture.up();
    await tester.pump();
  }

  testWidgets('a plain tap does not start recording or open the recorder', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    await tester.tap(find.byTooltip(VoiceStrings.record));
    await tester.pump(const Duration(milliseconds: 400));
    expect(recorder.startCalls, 0);
    expect(recorder.running, isFalse);
    expect(sent, isEmpty);
    expect(find.text(VoiceStrings.slideHelp), findsNothing);
    expect(find.text(VoiceStrings.starting), findsNothing);
    expect(find.byTooltip(VoiceStrings.stop), findsNothing);
    expect(find.byTooltip(VoiceStrings.record), findsOneWidget);
  });

  testWidgets('releasing before 250 ms never asks for the microphone', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byTooltip(VoiceStrings.record)),
    );
    await tester.pump(const Duration(milliseconds: 240));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(recorder.startCalls, 0);
    expect(find.text(VoiceStrings.slideHelp), findsNothing);
    expect(recorder.disposed, isFalse);
  });

  testWidgets('holding shows the strip and releasing sends a valid clip', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await hold(tester);
    expect(recorder.running, isTrue);
    expect(find.text(VoiceStrings.slideHelp), findsOneWidget);
    recorder.advance(const Duration(seconds: 2));
    recorder.hear(0.6);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sent.single.durationMs, 2000);
    expect(recorder.disposed, isTrue);
  });

  testWidgets('slide left shows pending cancel without cancelling until release', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await hold(tester);
    recorder.advance(const Duration(seconds: 2));
    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump();
    expect(find.text(VoiceStrings.releaseToCancel), findsOneWidget);
    expect(find.text(VoiceStrings.slideHelp), findsNothing);
    expect(recorder.running, isTrue);
    expect(recorder.cancelCalls, 0);
    expect(sent, isEmpty);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(recorder.cancelCalls, 1);
    expect(recorder.disposed, isTrue);
  });

  testWidgets('sliding back right leaves pending cancel and release sends', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await hold(tester);
    recorder.advance(const Duration(seconds: 2));
    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump();
    expect(find.text(VoiceStrings.releaseToCancel), findsOneWidget);
    await gesture.moveBy(const Offset(100, 0));
    await tester.pump();
    expect(find.text(VoiceStrings.releaseToCancel), findsNothing);
    expect(find.text(VoiceStrings.slideHelp), findsOneWidget);
    expect(recorder.cancelCalls, 0);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(recorder.cancelCalls, 0);
    expect(sent.single.durationMs, 2000);
    expect(recorder.disposed, isTrue);
  });

  testWidgets(
    'slide up locks hands-free with stop, pause, delete, send and listen back',
    (tester) async {
      final recorder = FakeVoiceRecorder();
      final player = FakeVoicePlayer();
      final sent = <VoiceClip>[];
      await show(tester, recorder, sent, player: player);
      final gesture = await hold(tester);
      recorder.advance(const Duration(seconds: 3));
      await gesture.moveBy(const Offset(0, -100));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(recorder.running, isTrue);
      expect(find.text(VoiceStrings.slideHelp), findsNothing);
      expect(find.byTooltip(VoiceStrings.discard), findsOneWidget);
      expect(find.byTooltip(VoiceStrings.pauseRecording), findsOneWidget);
      expect(find.byTooltip(VoiceStrings.stop), findsOneWidget);
      expect(find.byTooltip(VoiceStrings.send), findsOneWidget);
      await tester.tap(find.byTooltip(VoiceStrings.pauseRecording));
      await tester.pump();
      expect(recorder.paused, isTrue);
      await tester.tap(find.byTooltip(VoiceStrings.resume));
      await tester.pump();
      expect(recorder.paused, isFalse);
      await tester.tap(find.byTooltip(VoiceStrings.stop));
      await tester.pumpAndSettle();
      expect(recorder.running, isFalse);
      expect(find.byTooltip(VoiceStrings.discard), findsOneWidget);
      expect(find.byTooltip(VoiceStrings.listenBack), findsOneWidget);
      expect(find.byTooltip(VoiceStrings.send), findsOneWidget);
      await tester.tap(find.byTooltip(VoiceStrings.listenBack));
      await tester.pumpAndSettle();
      expect(player.loaded, isNotNull);
      await tester.tap(find.byTooltip(VoiceStrings.send));
      await tester.pumpAndSettle();
      expect(sent.single.durationMs, 3000);
      expect(player.disposed, isTrue);
    },
  );

  testWidgets('a short recording is discarded with the too-short toast', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await hold(tester);
    recorder.advance(const Duration(milliseconds: 200));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(find.text(VoiceStrings.tooShort), findsOneWidget);
    expect(recorder.disposed, isTrue);
  });

  testWidgets('a recording over 8 MB is discarded with the too-big toast', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder(bytes: List<int>.filled(8 * 1024 * 1024 + 1, 1));
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await hold(tester);
    recorder.advance(const Duration(seconds: 2));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(find.text(VoiceStrings.tooBig), findsOneWidget);
  });

  testWidgets('a held recording stops and sends at the five-minute cap', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await hold(tester);
    recorder.advance(const Duration(minutes: 5));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(sent.single.durationMs, 300000);
    expect(recorder.disposed, isTrue);
    await gesture.up();
  });

  testWidgets('the mic starts and stops hands-free with Enter and Space', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final semantics = tester.ensureSemantics();
    final micNode = tester.getSemantics(find.bySemanticsLabel(VoiceStrings.record));
    expect(micNode.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump();
    expect(recorder.running, isTrue);
    expect(find.byTooltip(VoiceStrings.stop), findsOneWidget);
    expect(find.byTooltip(VoiceStrings.pauseRecording), findsOneWidget);
    expect(find.byTooltip(VoiceStrings.discard), findsOneWidget);
    expect(find.byTooltip(VoiceStrings.send), findsOneWidget);

    recorder.advance(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(recorder.running, isFalse);
    expect(find.byTooltip(VoiceStrings.listenBack), findsOneWidget);
    expect(find.byTooltip(VoiceStrings.send), findsOneWidget);
    await tester.tap(find.byTooltip(VoiceStrings.send));
    await tester.pumpAndSettle();
    expect(sent.single.durationMs, 2000);
    semantics.dispose();
  });

  testWidgets('the mic is discoverable as one labelled button', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final semantics = tester.ensureSemantics();
    final node = tester.getSemantics(find.bySemanticsLabel(VoiceStrings.record));
    final data = node.getSemanticsData();
    expect(data.label, VoiceStrings.record);
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    final size = tester.getSize(find.byTooltip(VoiceStrings.record));
    expect(size.width, greaterThanOrEqualTo(44));
    expect(size.height, greaterThanOrEqualTo(44));
    semantics.dispose();
  });

  testWidgets(
    'the recording strip, pending cancel and locked controls fit 360 at 200 percent text in dark mode with reduced motion',
    (tester) async {
      final recorder = FakeVoiceRecorder();
      final sent = <VoiceClip>[];
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: yapTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: Scaffold(
            body: SafeArea(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: VoiceComposer(
                    enabled: true,
                    recorderFactory: () => recorder,
                    playerFactory: FakeVoicePlayer.new,
                    onSend: (clip) async => sent.add(clip),
                    builder: (_, mic) => mic,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final gesture = await hold(tester);
      recorder.advance(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(VoiceStrings.slideHelp), findsOneWidget);
      expect(tester.takeException(), isNull);
      await gesture.moveBy(const Offset(-100, 0));
      await tester.pump();
      expect(find.text(VoiceStrings.releaseToCancel), findsOneWidget);
      expect(tester.takeException(), isNull);
      await gesture.moveBy(const Offset(100, 100));
      await tester.pump();
      await gesture.moveBy(const Offset(0, -200));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(find.byTooltip(VoiceStrings.stop), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip(VoiceStrings.stop));
      await tester.pumpAndSettle();
      expect(find.byTooltip(VoiceStrings.send), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip(VoiceStrings.discard));
      await tester.pumpAndSettle();
      expect(find.byTooltip(VoiceStrings.record), findsOneWidget);
    },
  );
  testWidgets('a delayed pause does not overwrite a stop in progress', (
    tester,
  ) async {
    final recorder = _DelayedVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    await lockRecording(tester, recorder);
    await tester.tap(find.byTooltip(VoiceStrings.pauseRecording));
    await tester.pump();
    expect(recorder.pauseCalls, 1);
    expect(find.byTooltip(VoiceStrings.pauseRecording), findsOneWidget);
    await tester.tap(find.byTooltip(VoiceStrings.stop));
    await tester.pump();
    expect(find.text(VoiceStrings.finishing), findsOneWidget);
    recorder.pauseGate.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text(VoiceStrings.finishing), findsOneWidget);
    expect(find.byTooltip(VoiceStrings.resume), findsNothing);
    expect(find.byTooltip(VoiceStrings.stop), findsNothing);
    recorder.stopGate.complete();
    await tester.pumpAndSettle();
    expect(find.byTooltip(VoiceStrings.listenBack), findsOneWidget);
    expect(find.byTooltip(VoiceStrings.send), findsOneWidget);
    expect(recorder.disposeCalls, 1);
    expect(recorder.disposed, isTrue);
    expect(sent, isEmpty);
    await tester.tap(find.byTooltip(VoiceStrings.discard));
    await tester.pumpAndSettle();
    expect(recorder.disposeCalls, 1);
  });

  testWidgets('a delayed resume does not overwrite a stop in progress', (
    tester,
  ) async {
    final recorder = _DelayedVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    await lockRecording(tester, recorder);
    await tester.tap(find.byTooltip(VoiceStrings.pauseRecording));
    await tester.pump();
    recorder.pauseGate.complete();
    await tester.pump();
    await tester.pump();
    expect(recorder.paused, isTrue);
    expect(find.byTooltip(VoiceStrings.resume), findsOneWidget);
    await tester.tap(find.byTooltip(VoiceStrings.resume));
    await tester.pump();
    expect(recorder.resumeCalls, 1);
    expect(find.byTooltip(VoiceStrings.resume), findsOneWidget);
    await tester.tap(find.byTooltip(VoiceStrings.stop));
    await tester.pump();
    expect(find.text(VoiceStrings.finishing), findsOneWidget);
    recorder.resumeGate.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text(VoiceStrings.finishing), findsOneWidget);
    expect(find.byTooltip(VoiceStrings.pauseRecording), findsNothing);
    expect(find.byTooltip(VoiceStrings.resume), findsNothing);
    recorder.stopGate.complete();
    await tester.pumpAndSettle();
    expect(find.byTooltip(VoiceStrings.listenBack), findsOneWidget);
    expect(find.byTooltip(VoiceStrings.send), findsOneWidget);
    expect(recorder.disposeCalls, 1);
    await tester.tap(find.byTooltip(VoiceStrings.discard));
    await tester.pumpAndSettle();
    expect(recorder.disposeCalls, 1);
  });

  testWidgets('disposing while a stop is pending leaves disposal to finish', (
    tester,
  ) async {
    final recorder = _DelayedVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    await lockRecording(tester, recorder);
    await tester.tap(find.byTooltip(VoiceStrings.stop));
    await tester.pump();
    expect(find.text(VoiceStrings.finishing), findsOneWidget);
    expect(recorder.stopCalls, 1);
    expect(recorder.disposeCalls, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(recorder.disposeCalls, 0);
    recorder.stopGate.complete();
    await tester.pump();
    await tester.pump();
    expect(recorder.disposeCalls, 1);
    expect(recorder.disposed, isTrue);
  });

}

/// A recorder whose pause, resume and stop wait for the test to release them.
class _DelayedVoiceRecorder extends FakeVoiceRecorder {
  final pauseGate = Completer<void>();
  final resumeGate = Completer<void>();
  final stopGate = Completer<void>();
  int pauseCalls = 0;
  int resumeCalls = 0;
  int stopCalls = 0;
  int disposeCalls = 0;
  bool _disposed = false;

  @override
  Future<void> pause() async {
    pauseCalls++;
    await pauseGate.future;
    await super.pause();
  }

  @override
  Future<void> resume() async {
    resumeCalls++;
    await resumeGate.future;
    await super.resume();
  }

  @override
  Future<VoiceClip?> stop() async {
    stopCalls++;
    await stopGate.future;
    return super.stop();
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    if (_disposed) return;
    _disposed = true;
    await super.dispose();
  }
}
