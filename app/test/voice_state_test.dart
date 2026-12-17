// Voice messages in the app state: the limits that are checked before anything is sent, which
// messages count as played, and what plays next. Uses the real core (over FFI) but no server:
// the limit checks run before any request is made.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/audio/peaks.dart';
import 'package:yappitron/src/audio/voice_recorder.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';

VoiceClip _clip({int durationMs = 4000, int bytes = 1000, List<int>? peaks}) => VoiceClip(
      bytes: Uint8List(bytes),
      mime: 'audio/mp4;codecs=mp4a.40.2',
      durationMs: durationMs,
      peaks: peaks ?? peaksFromLevels(const [0.5]),
    );

Attachment _voice(int n, {bool mine = false}) => Attachment(
      id: 'blob$n',
      key: Uint8List(32),
      name: 'Voice message.m4a',
      mime: 'audio/mp4',
      size: 10,
      voice: true,
      durationMs: 3000,
      peaks: List.filled(64, 10),
    );

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  YapApp appWith(Conversation c) {
    final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://127.0.0.1:9');
    app.debugAddConversation(c);
    return app;
  }

  Conversation chat() => Conversation(id: 'c1', peer: 'bo', state: ConversationState.joined);

  group('sendVoice limits (checked before any request)', () {
    test('a recording under one second is refused', () async {
      final c = chat();
      final app = appWith(c);
      await expectLater(app.sendVoice(c, _clip(durationMs: 999)), throwsA(isA<ApiException>()));
    });

    test('exactly one second is allowed past the length check', () async {
      final c = chat();
      final app = appWith(c);
      // It gets past the limits and fails later, on the missing sign-in (no server in this test).
      await expectLater(app.sendVoice(c, _clip(durationMs: 1000)), throwsA(isNot(isA<ApiException>().having((e) => e.message, 'message', contains('short')))));
    });

    test('over five minutes is refused', () async {
      final c = chat();
      final app = appWith(c);
      await expectLater(
        app.sendVoice(c, _clip(durationMs: 5 * 60 * 1000 + 1)),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('5 minutes'))),
      );
    });

    test('over 8 MB is refused', () async {
      final c = chat();
      final app = appWith(c);
      await expectLater(
        app.sendVoice(c, _clip(bytes: 8 * 1024 * 1024 + 1)),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('8 MB'))),
      );
    });

    test('an empty clip is refused', () async {
      final c = chat();
      final app = appWith(c);
      await expectLater(app.sendVoice(c, _clip(bytes: 0)), throwsA(isA<ApiException>()));
    });

    test('a stale chat is refused before any upload', () async {
      final c = chat()..stale = true;
      final app = appWith(c);
      await expectLater(app.sendVoice(c, _clip()), throwsA(isA<ApiException>()));
    });
  });

  group('played marks and what plays next', () {
    test('an unplayed voice message is not played; playing marks it; the mark is kept on the conversation', () async {
      final c = chat();
      c.addMessage(ChatMessage(seq: 5, mine: false, time: DateTime.now(), text: '', attachments: [_voice(5)]));
      final app = appWith(c);
      expect(app.isPlayed('c1', 5), isFalse);
      await app.markPlayed('c1', 5);
      expect(app.isPlayed('c1', 5), isTrue);
      expect(c.playedVoice, {5});
      // Marking again changes nothing.
      await app.markPlayed('c1', 5);
      expect(c.playedVoice, {5});
    });

    test('my own voice messages count as played', () {
      final c = chat();
      c.addMessage(ChatMessage(seq: 3, mine: true, time: DateTime.now(), text: '', attachments: [_voice(3)]));
      expect(appWith(c).isPlayed('c1', 3), isTrue);
    });

    test('unknown conversations and sequence numbers are not played', () {
      final app = appWith(chat());
      expect(app.isPlayed('nope', 1), isFalse);
      expect(app.isPlayed('c1', 1), isFalse);
    });

    test('nextUnplayedVoice skips played ones, mine, text-only and expired messages', () {
      final c = chat();
      final now = DateTime.now();
      c.addMessage(ChatMessage(seq: 1, mine: false, time: now, text: '', attachments: [_voice(1)]));
      c.addMessage(ChatMessage(seq: 2, mine: false, time: now, text: 'hello'));
      c.addMessage(ChatMessage(seq: 3, mine: true, time: now, text: '', attachments: [_voice(3)]));
      c.addMessage(ChatMessage(seq: 4, mine: false, time: now, text: '', attachments: [_voice(4)]));
      c.addMessage(ChatMessage(
        seq: 5,
        mine: false,
        time: now.subtract(const Duration(days: 2)),
        text: '',
        ex: 60,
        attachments: [_voice(5)],
      ));
      c.addMessage(ChatMessage(seq: 6, mine: false, time: now, text: '', attachments: [_voice(6)]));
      c.playedVoice.add(4);
      final app = appWith(c);

      expect(app.nextUnplayedVoice('c1', 0)?.message.seq, 1);
      expect(app.nextUnplayedVoice('c1', 1)?.message.seq, 6);
      expect(app.nextUnplayedVoice('c1', 6), isNull);
      final next = app.nextUnplayedVoice('c1', 0)!;
      expect(next.voice.isVoice, isTrue);
      expect(app.nextUnplayedVoice('nope', 0), isNull);
    });
  });
}
