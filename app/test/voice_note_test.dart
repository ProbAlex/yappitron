// The voice note bubble: its controls are plain gestures and semantics, never a Material
// Slider. A Material Slider's value-indicator overlay brings a full-screen semantics node
// on Flutter web that blocks clicks on the play button beside the waveform.

import 'dart:typed_data';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/chat/voice_note.dart';
import 'package:yappitron/src/ui/chat/voice_playback.dart';
import 'package:yappitron/src/ui/strings/voice.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

class _RecordingPlayback extends VoicePlayback {
  _RecordingPlayback(super.app, super.conversationId);

  final plays = <double?>[];
  final seeks = <double>[];

  @override
  Future<void> play(ChatMessage message, Attachment voice, {double? seekTo}) async {
    plays.add(seekTo);
  }

  @override
  Future<void> seek(double fraction) async {
    seeks.add(fraction);
  }
}

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  testWidgets(
    'a voice note has a labelled scrub handle with slider actions and no Material Slider',
    (tester) async {
      final app = YapApp(
        core: core,
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:9',
      );
      app.device.autoDownloadVoice = false;
      app.debugAddConversation(
        Conversation(id: 'c1', peer: 'bo', state: ConversationState.joined),
      );
      final attachment = Attachment(
        id: 'blob1',
        key: Uint8List(32),
        name: 'Voice message.m4a',
        mime: 'audio/mp4',
        size: 10,
        voice: true,
        durationMs: 5000,
        peaks: List.filled(64, 100),
      );
      final message = ChatMessage(
        seq: 1,
        mine: false,
        time: DateTime.now(),
        text: '',
        attachments: [attachment],
      );
      final playback = _RecordingPlayback(app, 'c1');
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          theme: yapTheme(Brightness.light),
          home: Scaffold(
            body: Center(
              child: VoicePlaybackScope(
                playback: playback,
                child: VoiceNote(
                  app: app,
                  conversationId: 'c1',
                  message: message,
                  attachment: attachment,
                  width: 320,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(Slider), findsNothing);
      expect(find.byTooltip(VoiceStrings.download), findsOneWidget);

      final scrub = tester.getSemantics(
        find.bySemanticsLabel(VoiceStrings.scrub),
      );
      final data = scrub.getSemanticsData();
      expect(data.value, '0:00');
      expect(data.hasAction(SemanticsAction.increase), isTrue);
      expect(data.hasAction(SemanticsAction.decrease), isTrue);
      expect(data.flagsCollection.isSlider, isTrue);

      // Tapping the waveform starts playback at that fraction.
      await tester.tap(find.bySemanticsLabel(VoiceStrings.scrub));
      await tester.pump();
      expect(playback.plays, hasLength(1));
      expect(playback.plays.single, closeTo(0.5, 0.05));

      // The screen reader's increment action moves by one step from the current position.
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        scrub.id,
        SemanticsAction.increase,
      );
      await tester.pump();
      expect(playback.plays, hasLength(2));
      expect(playback.plays.last, closeTo(0.05, 0.001));
      handle.dispose();
    },
  );
}
