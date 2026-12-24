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
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: yapTheme(Brightness.light),
        home: Scaffold(
          body: Center(
            child: VoiceComposer(
              enabled: true,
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

  testWidgets('holding and releasing records and sends a valid voice clip', (
    tester,
  ) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byTooltip(VoiceStrings.record)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(recorder.running, isTrue);
    recorder.advance(const Duration(seconds: 2));
    recorder.hear(0.6);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sent.single.durationMs, 2000);
    expect(recorder.disposed, isTrue);
  });

  testWidgets('slide left cancels without sending', (tester) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byTooltip(VoiceStrings.record)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    recorder.advance(const Duration(seconds: 2));
    await gesture.moveBy(const Offset(-100, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(recorder.cancelCalls, 1);
    expect(recorder.disposed, isTrue);
  });

  testWidgets(
    'slide up locks the recording, stop offers listen-back and send',
    (tester) async {
      final recorder = FakeVoiceRecorder();
      final player = FakeVoicePlayer();
      final sent = <VoiceClip>[];
      await show(tester, recorder, sent, player: player);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byTooltip(VoiceStrings.record)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      recorder.advance(const Duration(seconds: 3));
      await gesture.moveBy(const Offset(0, -100));
      await gesture.up();
      await tester.pump();
      expect(recorder.running, isTrue);
      await tester.tap(find.byTooltip(VoiceStrings.pauseRecording));
      await tester.pump();
      expect(recorder.paused, isTrue);
      await tester.tap(find.byTooltip(VoiceStrings.resume));
      await tester.pump();
      expect(recorder.paused, isFalse);
      await tester.tap(find.byTooltip(VoiceStrings.stop));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(VoiceStrings.listenBack));
      await tester.pumpAndSettle();
      expect(player.loaded, isNotNull);
      await tester.tap(find.byTooltip(VoiceStrings.send));
      await tester.pumpAndSettle();
      expect(sent.single.durationMs, 3000);
      expect(player.disposed, isTrue);
    },
  );

  testWidgets('a held recording stops and sends at the five-minute cap', (tester) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await tester.startGesture(tester.getCenter(find.byTooltip(VoiceStrings.record)));
    await tester.pump(const Duration(milliseconds: 300));
    recorder.advance(const Duration(minutes: 5));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(sent.single.durationMs, 300000);
    expect(recorder.disposed, isTrue);
    await gesture.up();
  });

  testWidgets('a short recording is discarded', (tester) async {
    final recorder = FakeVoiceRecorder();
    final sent = <VoiceClip>[];
    await show(tester, recorder, sent);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byTooltip(VoiceStrings.record)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    recorder.advance(const Duration(milliseconds: 200));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(find.text(VoiceStrings.tooShort), findsOneWidget);
  });
}
