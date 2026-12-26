// Disappearing messages, without a server or the core: when a message expires, which timer applies
// (agreed, per chat, or the default), the `ex` stamp, the highest-sequence-wins rule for timer
// control messages, and the prune boundary sent to the server. The server calls are checked
// against a real server in e2e_native_test.dart.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings.dart';

/// The core is never called by these tests.
class _NoCore implements CoreBackend {
  @override
  Uint8List call(Uint8List request) => throw StateError('no core in this test');

  @override
  Future<Uint8List> callAsync(Uint8List request) async => call(request);
}

YapApp _app({int defaultTimer = 0}) {
  final app = YapApp(core: YapCore(_NoCore()), store: MemoryStore(), serverUrl: 'http://127.0.0.1:1');
  app.settings = AppSettings(disappearAfterSeconds: defaultTimer);
  return app;
}

ChatMessage _msg(int seq, DateTime at, {int ex = 0, String? ctl}) =>
    ChatMessage(seq: seq, mine: false, time: at, text: 'm$seq', ex: ex, ctl: ctl, sender: 'bob');

void main() {
  final t0 = DateTime(2026, 12, 16, 12);

  group('expiry', () {
    test('a message with no timer never expires', () {
      expect(_msg(1, t0).expiredAt(t0.add(const Duration(days: 9999))), isFalse);
      expect(_msg(1, t0).expiresAt, isNull);
    });

    test('a timed message expires exactly when ts + ex has passed', () {
      final m = _msg(2, t0, ex: 60);
      expect(m.expiresAt, t0.add(const Duration(seconds: 60)));
      expect(m.expiredAt(t0.add(const Duration(seconds: 59, milliseconds: 999))), isFalse);
      expect(m.expiredAt(t0.add(const Duration(seconds: 60))), isTrue);
    });

    test('ex survives the local store (JSON round trip), and is absent when zero', () {
      final m = ChatMessage.fromJson(_msg(3, t0, ex: 3600).toJson());
      expect(m.ex, 3600);
      expect(_msg(4, t0).toJson().containsKey('ex'), isFalse);
    });
  });

  group('ex stamping', () {
    test('off stamps nothing, a timer stamps its seconds, a test scale shrinks it', () {
      expect(stampFor(0), 0);
      expect(stampFor(86400), 86400);
      expect(stampFor(3600, scale: 1 / 3600), 1, reason: 'the native test runs an hour as a second');
      expect(stampFor(1, scale: 0.0001), 1, reason: 'never below one second while a timer is on');
      expect(stampFor(999999999), maxTimerSeconds, reason: 'clamped to the largest timer');
    });
  });

  group('which timer applies', () {
    test('the agreed timer beats the default, and "off" agreed beats a default', () {
      final app = _app(defaultTimer: 86400);
      final c = Conversation(id: 'c', peer: 'bob', state: ConversationState.joined);
      expect(app.timerSecondsFor(c), 86400, reason: 'no timer message yet: the default');
      applyTimerControl(c, 5, {'s': 3600});
      expect(app.timerSecondsFor(c), 3600);
      applyTimerControl(c, 9, {'s': 0});
      expect(app.timerSecondsFor(c), 0, reason: 'agreed off wins over the default');
    });

    test('a per-chat choice applies to a chat with no agreed timer, and beats the default', () {
      final app = _app(defaultTimer: 86400);
      final c = Conversation(id: 'c', peer: 'bob', state: ConversationState.joined);
      c.chat.disappearAfterSeconds = 604800;
      expect(app.timerSecondsFor(c), 604800);
    });
  });

  group('the highest sequence number wins', () {
    test('an older timer message does not replace a newer one, whatever the arrival order', () {
      final c = Conversation(id: 'c', peer: 'bob', state: ConversationState.joined);
      applyTimerControl(c, 7, {'s': 604800});
      applyTimerControl(c, 3, {'s': 3600});
      expect((c.timerSeconds, c.timerSeq), (604800, 7));
      applyTimerControl(c, 7, {'s': 3600});
      expect((c.timerSeconds, c.timerSeq), (604800, 7), reason: 'the same message twice changes nothing');
      applyTimerControl(c, 12, {'s': 0});
      expect((c.timerSeconds, c.timerSeq), (0, 12));
    });

    test('a malformed timer payload is ignored', () {
      final c = Conversation(id: 'c', peer: 'bob', state: ConversationState.joined);
      applyTimerControl(c, 4, {'s': 'soon'});
      applyTimerControl(c, 4, {});
      expect((c.timerSeconds, c.timerSeq), (0, 0));
    });
  });

  group('prune boundary', () {
    test('everything before the first ordinary message that has not expired', () {
      final msgs = [
        _msg(10, t0, ex: 60), // expires at t0 + 60 s
        _msg(11, t0.add(const Duration(seconds: 30)), ex: 60), // expires at t0 + 90 s
        _msg(12, t0.add(const Duration(seconds: 40)), ex: 60),
      ];
      // At t0 + 60 s, message 10 is gone and 11 is still there: the boundary is 10.
      expect(pruneBoundary(msgs, 12, t0.add(const Duration(seconds: 60))), 10);
    });

    test('a control message or a system line does not hold the boundary back', () {
      final msgs = [_msg(20, t0, ctl: 'timer'), _msg(21, t0, ctl: 'sys'), _msg(22, t0, ex: 60)];
      final later = t0.add(const Duration(seconds: 60));
      expect(pruneBoundary(msgs, 22, later), 22, reason: 'everything ordinary has expired');
    });

    test('an ordinary message that never expires holds it back', () {
      final msgs = [_msg(30, t0), _msg(31, t0, ex: 1)];
      expect(pruneBoundary(msgs, 31, t0.add(const Duration(hours: 5))), 29);
    });

    test('with nothing held, the boundary is the last processed sequence number', () {
      expect(pruneBoundary(const [], 40, t0), 40);
    });
  });
}
