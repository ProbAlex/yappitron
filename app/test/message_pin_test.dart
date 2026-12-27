// Pinned messages: `pin` controls applied to plain conversations, stored in the conversation
// record, the app's action and its wire payload. Run with:
//   flutter test test/message_pin_test.dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/message_controls.dart';
import 'package:yappitron/src/state/models.dart';

final _t0 = DateTime(2026, 12, 17, 9);

Conversation _chat({bool group = false, List<ChatMessage>? messages}) =>
    Conversation(
      id: 'c1',
      peer: group ? 'bo, cy' : 'bo',
      state: ConversationState.joined,
      kind: group ? 'group' : 'dm',
      messages: messages,
    );

ChatMessage _text(
  int seq, {
  String sender = 'bo',
  String text = 'hello',
  DateTime? at,
  int ex = 0,
}) => ChatMessage(
  seq: seq,
  mine: sender == 'me',
  time: at ?? _t0,
  text: text,
  sender: sender,
  ex: ex,
);

ChatMessage _ctl(
  int seq,
  String sender,
  String ctl,
  Map<String, dynamic> data, {
  DateTime? at,
}) => ChatMessage(
  seq: seq,
  mine: sender == 'me',
  time: at ?? _t0.add(Duration(seconds: seq)),
  text: '',
  sender: sender,
  ctl: ctl,
  data: data,
);

/// The parts of a message that a pin can change, for comparing two copies of a chat.
List<Object?> _shown(Conversation c) => [
  for (final m in c.messages) [m.seq, m.text, m.retracted, m.pinned],
];

void main() {
  group('pin controls', () {
    test('pin and unpin round trip on any member\'s ordinary message', () {
      final c = _chat(
        group: true,
        messages: [_text(3, sender: 'bo'), _text(4, sender: 'me')],
      );
      expect(c.messageAt(3)!.pinned, isFalse);
      expect(c.pinnedMessages, isEmpty);

      // Another member pins Bob's message.
      applyMessageControl(c, _ctl(5, 'cy', 'pin', {'t': 3, 'on': true}));
      expect(c.messageAt(3)!.pinned, isTrue);
      expect(c.pinnedMessages.map((m) => m.seq), [3]);

      // Anyone may pin my message too.
      applyMessageControl(c, _ctl(6, 'bo', 'pin', {'t': 4, 'on': true}));
      expect(c.messageAt(4)!.pinned, isTrue);

      // Unpinning removes it again.
      applyMessageControl(c, _ctl(7, 'bo', 'pin', {'t': 3, 'on': false}));
      expect(c.messageAt(3)!.pinned, isFalse);
      expect(c.pinnedMessages.map((m) => m.seq), [4]);
    });

    test('the highest control sequence number wins, whatever order the controls arrive in', () {
      // Newer pin arrives before older unpin: still pinned.
      final a = _chat(messages: [_text(3)]);
      applyMessageControl(a, _ctl(7, 'cy', 'pin', {'t': 3, 'on': true}));
      applyMessageControl(a, _ctl(6, 'di', 'pin', {'t': 3, 'on': false}));
      expect(a.messageAt(3)!.pinned, isTrue);

      // Reverse order.
      final b = _chat(messages: [_text(3)]);
      applyMessageControl(b, _ctl(6, 'di', 'pin', {'t': 3, 'on': false}));
      applyMessageControl(b, _ctl(7, 'cy', 'pin', {'t': 3, 'on': true}));
      expect(b.messageAt(3)!.pinned, isTrue);

      // Newer unpin wins over an older pin.
      final c = _chat(messages: [_text(3)]);
      applyMessageControl(c, _ctl(8, 'di', 'pin', {'t': 3, 'on': false}));
      applyMessageControl(c, _ctl(7, 'cy', 'pin', {'t': 3, 'on': true}));
      expect(c.messageAt(3)!.pinned, isFalse);
    });

    test('the same control twice is a no-op, and an older late one changes nothing', () {
      final c = _chat(messages: [_text(3)]);
      final pin = _ctl(6, 'cy', 'pin', {'t': 3, 'on': true});
      applyMessageControl(c, pin);
      expect(c.messageAt(3)!.pinned, isTrue);
      applyMessageControl(c, pin);
      expect(c.messageAt(3)!.pinned, isTrue);
      final before = jsonEncode(c.targetControls[3]!.toJson());
      applyMessageControl(c, _ctl(5, 'di', 'pin', {'t': 3, 'on': false}));
      expect(c.messageAt(3)!.pinned, isTrue);
      expect(jsonEncode(c.targetControls[3]!.toJson()), before);
    });

    test('order independence across several members and controls', () {
      final controls = [
        _ctl(6, 'cy', 'pin', {'t': 3, 'on': true}),
        _ctl(7, 'di', 'pin', {'t': 3, 'on': false}),
        _ctl(8, 'bo', 'pin', {'t': 3, 'on': true}),
        _ctl(9, 'cy', 'pin', {'t': 3, 'on': false}),
      ];
      final forward = _chat(messages: [_text(3)]);
      final backward = _chat(messages: [_text(3)]);
      final twice = _chat(messages: [_text(3)]);
      for (final m in controls) {
        applyMessageControl(forward, m);
      }
      for (final m in controls.reversed) {
        applyMessageControl(backward, m);
      }
      for (var pass = 0; pass < 2; pass++) {
        for (final m in controls) {
          applyMessageControl(twice, m);
        }
      }
      expect(_shown(forward), _shown(backward));
      expect(_shown(forward), _shown(twice));
      expect(forward.messageAt(3)!.pinned, isFalse, reason: 'seq 9 is the newest');
      expect(forward.targetControls[3]!.pinSeq, 9);
    });

    test('a pin before its target still applies when the message arrives later', () {
      final c = _chat();
      applyMessageControl(c, _ctl(5, 'cy', 'pin', {'t': 3, 'on': true}));
      expect(c.messages, isEmpty);
      c.addMessage(_text(3));
      expect(c.messageAt(3)!.pinned, isTrue);
      expect(c.pinnedMessages.map((m) => m.seq), [3]);
    });

    test('malformed pin payloads are ignored', () {
      final c = _chat(
        messages: [_text(3), _ctl(4, 'bo', 'react', {'t': 3, 'e': '👍', 'on': true})],
      );
      final bad = <ChatMessage>[
        _ctl(5, 'bo', 'pin', {'t': '3', 'on': true}),
        _ctl(6, 'bo', 'pin', {'t': 0, 'on': true}),
        _ctl(7, 'bo', 'pin', {'t': -1, 'on': true}),
        _ctl(8, 'bo', 'pin', {'t': 3.0, 'on': true}),
        _ctl(9, 'bo', 'pin', {'on': true}),
        _ctl(10, 'bo', 'pin', {'t': 3}),
        _ctl(11, 'bo', 'pin', {'t': 3, 'on': 'yes'}),
        _ctl(12, 'bo', 'pin', {'t': 3, 'on': 1}),
        _ctl(13, '', 'pin', {'t': 3, 'on': true}),
        ChatMessage(
          seq: 14,
          mine: false,
          time: _t0,
          text: '',
          sender: 'bo',
          ctl: 'pin',
        ),
      ];
      for (final m in bad) {
        applyMessageControl(c, m);
      }
      expect(c.messageAt(3)!.pinned, isFalse);
      expect(c.targetControls[3]?.pinSeq ?? 0, 0);
    });

    test('a pin targeting a control sequence is rejected in either arrival order', () {
      // The control arrives first, then a pin names its sequence number.
      final controlFirst = _chat();
      applyMessageControl(
        controlFirst,
        _ctl(4, 'bo', 'react', {'t': 99, 'e': '👍', 'on': true}),
      );
      expect(controlFirst.controlSeqs, contains(4));
      applyMessageControl(controlFirst, _ctl(5, 'cy', 'pin', {'t': 4, 'on': true}));
      expect(controlFirst.targetControls.containsKey(4), isFalse);
      expect(controlFirst.pinnedMessages, isEmpty);
      final mc = controlFirst.metaJson()['mc'] as Map<String, dynamic>?;
      expect(mc?.containsKey('4') ?? false, isFalse);

      // The pin arrives first, then seq 7 turns out to be a control message.
      final pinFirst = _chat();
      applyMessageControl(pinFirst, _ctl(9, 'cy', 'pin', {'t': 7, 'on': true}));
      expect(pinFirst.targetControls[7]?.pinned, isTrue, reason: 'stored until seq 7 is known');
      applyMessageControl(pinFirst, _ctl(7, 'bo', 'react', {'t': 99, 'e': '👍', 'on': true}));
      expect(pinFirst.controlSeqs, contains(7));
      expect(pinFirst.targetControls.containsKey(7), isFalse);
      final mc2 = pinFirst.metaJson()['mc'] as Map<String, dynamic>?;
      expect(mc2?.containsKey('7') ?? false, isFalse);
      expect(pinFirst.pinnedMessages, isEmpty);
    });

    test('retracting the target clears its pin and a deleted message is never shown pinned', () {
      final c = _chat(messages: [_text(3, sender: 'bo')]);
      applyMessageControl(c, _ctl(4, 'cy', 'pin', {'t': 3, 'on': true}));
      expect(c.messageAt(3)!.pinned, isTrue);

      applyMessageControl(c, _ctl(5, 'bo', 'retract', {'t': 3}));
      expect(c.messageAt(3)!.retracted, isTrue);
      expect(c.messageAt(3)!.pinned, isFalse);
      expect(c.pinnedMessages, isEmpty);
      expect(c.targetControls[3]!.pinSeq, 0);
      expect(c.targetControls[3]!.pinned, isFalse);
      expect(c.targetControls[3]!.toJson().containsKey('p'), isFalse);
      final mc = c.metaJson()['mc'] as Map<String, dynamic>;
      expect((mc['3'] as Map<String, dynamic>).containsKey('p'), isFalse);

      // Even a newer pin control cannot show a retracted message as pinned, and it must not
      // leave stored pin state behind either.
      applyMessageControl(c, _ctl(6, 'cy', 'pin', {'t': 3, 'on': true}));
      expect(c.messageAt(3)!.pinned, isFalse);
      expect(c.pinnedMessages, isEmpty);
      expect(c.targetControls[3]!.pinSeq, 0);
      expect(c.targetControls[3]!.toJson().containsKey('p'), isFalse);
    });

    test('a retract from someone other than the author does not clear the pin', () {
      final c = _chat(messages: [_text(3, sender: 'bo')]);
      applyMessageControl(c, _ctl(4, 'cy', 'pin', {'t': 3, 'on': true}));
      applyMessageControl(c, _ctl(5, 'cy', 'retract', {'t': 3}));
      expect(c.messageAt(3)!.retracted, isFalse);
      expect(c.messageAt(3)!.pinned, isTrue);
    });
  });

  group('stored pin state', () {
    test('TargetControls keeps pin state in JSON and tolerates malformed pin entries', () {
      final tc = TargetControls()
        ..pinSeq = 7
        ..pinned = true;
      final j = jsonDecode(jsonEncode(tc.toJson())) as Map<String, dynamic>;
      expect(j['p'], {'s': 7, 'on': true});
      final back = TargetControls.fromJson(j);
      expect(back.pinSeq, 7);
      expect(back.pinned, isTrue);
      expect(back.isEmpty, isFalse);

      final unpinned = TargetControls.fromJson({
        'p': {'s': 9, 'on': false},
      });
      expect(unpinned.pinSeq, 9);
      expect(unpinned.pinned, isFalse);
      expect(unpinned.toJson()['p'], {'s': 9, 'on': false});

      expect(TargetControls.fromJson({'p': 'nope'}).pinSeq, 0);
      expect(TargetControls.fromJson({'p': {'s': 0, 'on': true}}).pinSeq, 0);
      expect(TargetControls.fromJson({'p': {'s': '3', 'on': true}}).pinSeq, 0);
      expect(TargetControls.fromJson({'p': {'s': 3, 'on': 'yes'}}).pinSeq, 0);
      expect(TargetControls().isEmpty, isTrue);
    });

    test('a pin survives the conversation record save and load, and an unpin stays newest', () {
      final c = _chat(messages: [_text(3)]);
      applyMessageControl(c, _ctl(4, 'cy', 'pin', {'t': 3, 'on': true}));
      final loaded = Conversation.fromMeta(
        jsonDecode(jsonEncode(c.metaJson())) as Map<String, dynamic>,
      );
      loaded.addMessage(_text(3));
      expect(loaded.messageAt(3)!.pinned, isTrue);
      expect(loaded.pinnedMessages.map((m) => m.seq), [3]);

      // Unpin at seq 5 and reload: an older pin arriving later cannot undo it.
      applyMessageControl(c, _ctl(5, 'cy', 'pin', {'t': 3, 'on': false}));
      final afterUnpin = Conversation.fromMeta(
        jsonDecode(jsonEncode(c.metaJson())) as Map<String, dynamic>,
      );
      afterUnpin.addMessage(_text(3));
      expect(afterUnpin.messageAt(3)!.pinned, isFalse);
      expect(afterUnpin.targetControls[3]!.pinSeq, 5);
      applyMessageControl(afterUnpin, _ctl(4, 'di', 'pin', {'t': 3, 'on': true}));
      expect(afterUnpin.messageAt(3)!.pinned, isFalse);
    });

    test('retracting a pinned message clears stored pin state through save and reload', () {
      final c = _chat(messages: [_text(3, sender: 'bo')]);
      applyMessageControl(c, _ctl(4, 'cy', 'pin', {'t': 3, 'on': true}));
      applyMessageControl(c, _ctl(5, 'bo', 'retract', {'t': 3}));
      expect(c.targetControls[3]!.toJson().containsKey('p'), isFalse);
      final meta = jsonDecode(jsonEncode(c.metaJson())) as Map<String, dynamic>;
      expect(((meta['mc'] as Map<String, dynamic>)['3'] as Map<String, dynamic>).containsKey('p'), isFalse);
      final loaded = Conversation.fromMeta(meta);
      loaded.addMessage(_text(3, sender: 'bo'));
      expect(loaded.messageAt(3)!.retracted, isTrue);
      expect(loaded.messageAt(3)!.pinned, isFalse);
      expect(loaded.targetControls[3]!.pinSeq, 0);
      expect(loaded.targetControls[3]!.pinned, isFalse);
      expect(loaded.targetControls[3]!.toJson().containsKey('p'), isFalse);
      expect(loaded.pinnedMessages, isEmpty);
    });

    test('controls delivered through the archive reject pins for their sequence in both orders', () {
      YapApp app() {
        final a = YapApp(
          core: YapCore(_NoBackend()),
          store: MemoryStore(),
          serverUrl: 'http://127.0.0.1:1',
        );
        a.debugAddConversation(
          Conversation(id: 'c1', peer: 'bo', state: ConversationState.joined),
        );
        return a;
      }

      Map<String, dynamic> row(String ctl, Map<String, dynamic> cd, {String sender = 'bo'}) => {
        'f': 'them',
        'u': sender,
        't': _t0.millisecondsSinceEpoch,
        'x': '',
        'c': ctl,
        'd': cd,
      };

      // The control arrives through the archive first, then the pin targeting its seq.
      final first = app();
      first.debugApplyArchiveRow('c1', 7, row('react', {'t': 99, 'e': '👍', 'on': true}));
      first.debugApplyArchiveRow('c1', 9, row('pin', {'t': 7, 'on': true}, sender: 'cy'));
      final c1 = first.conversation('c1')!;
      expect(c1.controlSeqs, containsAll([7, 9]));
      expect(c1.targetControls.containsKey(7), isFalse);
      expect(c1.pinnedMessages, isEmpty);
      final mc1 = c1.metaJson()['mc'] as Map<String, dynamic>?;
      expect(mc1?.containsKey('7') ?? false, isFalse);

      // The pin arrives first through the archive, then seq 7 turns out to be a control.
      final second = app();
      second.debugApplyArchiveRow('c1', 9, row('pin', {'t': 7, 'on': true}, sender: 'cy'));
      expect(second.conversation('c1')!.targetControls[7]?.pinned, isTrue);
      second.debugApplyArchiveRow('c1', 7, row('react', {'t': 99, 'e': '👍', 'on': true}));
      final c2 = second.conversation('c1')!;
      expect(c2.controlSeqs, contains(7));
      expect(c2.targetControls.containsKey(7), isFalse);
      final meta = jsonDecode(jsonEncode(c2.metaJson())) as Map<String, dynamic>;
      final back = Conversation.fromMeta(meta);
      expect(back.controlSeqs, contains(7));
      expect(back.targetControls.containsKey(7), isFalse);
      expect(back.pinnedMessages, isEmpty);
    });

    test('a pin control replayed from the archive pins its target and survives reload', () {
      final app = YapApp(
        core: YapCore(_NoBackend()),
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:1',
      );
      final c = _chat(messages: [_text(10, sender: 'bo', text: 'archive target')]);
      app.debugAddConversation(c);
      final row = {
        'f': 'them',
        'u': 'cy',
        't': _t0.millisecondsSinceEpoch,
        'x': '',
        'c': 'pin',
        'd': {'t': 10, 'on': true},
      };
      app.debugApplyArchiveRow('c1', 11, row);
      expect(c.messageAt(10)!.pinned, isTrue);
      expect(c.pinnedMessages.map((m) => m.seq), [10]);
      expect(c.controlSeqs, contains(11));

      // Replaying the same archive row is harmless.
      app.debugApplyArchiveRow('c1', 11, row);
      expect(c.messageAt(10)!.pinned, isTrue);

      final meta = jsonDecode(jsonEncode(c.metaJson())) as Map<String, dynamic>;
      final back = Conversation.fromMeta(meta);
      back.addMessage(_text(10, sender: 'bo', text: 'archive target'));
      expect(back.messageAt(10)!.pinned, isTrue);
      expect(back.pinnedMessages.map((m) => m.seq), [10]);
      expect(back.controlSeqs, contains(11));
    });

    test('a pin targeting a control received from the real log is rejected and control seqs survive reload', () async {
      final core = YapCore(await openBackend());
      final convId = newUuid();
      final gid = uuidBytes(convId);
      final alice = core.deviceNew('alice/pinlog');
      final bob = core.deviceNew('bob/pinlog');
      core.convCreate(alice, gid);
      final added = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
      core.convJoin(bob, added.welcome);
      final app = YapApp(
        core: core,
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:1',
      );
      app.username = 'alice';
      app.debugSetDevice(alice);
      app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 9)));
      app.debugAddConversation(
        Conversation(id: convId, peer: 'bob', state: ConversationState.joined),
      );
      var seq = 0;
      Future<int> fromBob(Map<String, dynamic> payload) async {
        final ct = core.convEncrypt(
          bob,
          gid,
          Uint8List.fromList(utf8.encode(jsonEncode({
            'v': 2,
            'ts': _t0.millisecondsSinceEpoch,
            ...payload,
          }))),
        );
        final s = ++seq;
        await app.debugApplyLogEntry(convId, s, ct);
        return s;
      }

      final reactSeq = await fromBob({
        'body': '',
        'ctl': 'react',
        'cd': {'t': 99, 'e': '👍', 'on': true},
      });
      final pinSeq = await fromBob({
        'body': '',
        'ctl': 'pin',
        'cd': {'t': reactSeq, 'on': true},
      });
      final c = app.conversation(convId)!;
      expect(c.messages, isEmpty, reason: 'non-system controls are never stored as messages');
      expect(c.controlSeqs, containsAll([reactSeq, pinSeq]));
      expect(c.targetControls.containsKey(reactSeq), isFalse);
      expect(c.pinnedMessages, isEmpty);
      final meta = jsonDecode(jsonEncode(c.metaJson())) as Map<String, dynamic>;
      final back = Conversation.fromMeta(meta);
      expect(back.controlSeqs, containsAll([reactSeq, pinSeq]));
      expect(back.targetControls.containsKey(reactSeq), isFalse);
    });

    test('pinnedMessages returns newest first and skips retracted, expired and control messages', () {
      final t1 = _t0;
      final t2 = _t0.add(const Duration(seconds: 10));
      final t3 = _t0.add(const Duration(seconds: 20));
      final expiredAt = DateTime.now().subtract(const Duration(seconds: 5));
      final c = _chat(
        messages: [
          _text(2, text: 'older', at: t1, sender: 'bo'),
          _text(3, text: 'same time a', at: t2, sender: 'bo'),
          _text(4, text: 'same time b', at: t2, sender: 'cy'),
          _text(5, text: 'newest', at: t3, sender: 'bo'),
          _text(6, text: 'deleted', at: t3, sender: 'bo'),
          _text(7, text: 'expires', at: expiredAt, sender: 'bo', ex: 1),
          _ctl(8, 'bo', 'pin', {'t': 2, 'on': true}),
        ],
      );
      for (final seq in [2, 3, 4, 5, 6, 7]) {
        applyMessageControl(c, _ctl(10 + seq, 'cy', 'pin', {'t': seq, 'on': true}));
      }
      applyMessageControl(c, _ctl(20, 'bo', 'retract', {'t': 6}));
      // Control message seq 8 cannot be pinned either.
      applyMessageControl(c, _ctl(30, 'cy', 'pin', {'t': 8, 'on': true}));
      expect(c.pinnedMessages.map((m) => m.seq), [5, 4, 3, 2]);
    });

    test('the app returns pinned messages for a held chat and nothing for an unknown one', () {
      final c = _chat(messages: [_text(3), _text(4, sender: 'cy')]);
      applyMessageControl(c, _ctl(5, 'bo', 'pin', {'t': 4, 'on': true}));
      final app = YapApp(
        core: YapCore(_NoBackend()),
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:1',
      );
      app.debugAddConversation(c);
      expect(app.pinnedMessages('c1').map((m) => m.seq), [4]);
      expect(app.pinnedMessages('missing'), isEmpty);
      app.blockedUsernames = {'cy'};
      expect(app.pinnedMessages('c1'), isEmpty, reason: 'a blocked sender is hidden');
    });
  });

  group('setMessagePinned', () {
    test('refuses a missing chat, missing message, deleted message or control message', () async {
      final app = YapApp(
        core: YapCore(_NoBackend()),
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:1',
      );
      final c = _chat(
        messages: [
          _text(3),
          _text(4)..retracted = true,
          _ctl(5, 'bo', 'react', {'t': 3, 'e': '👍', 'on': true}),
        ],
      );
      app.debugAddConversation(c);
      for (final (id, seq) in [('missing', 3), ('c1', 99), ('c1', 4), ('c1', 5)]) {
        await expectLater(
          app.setMessagePinned(id, seq, true),
          throwsA(
            isA<MessageActionException>().having(
              (e) => e.failure,
              'failure',
              MessageActionFailure.notFound,
            ),
          ),
        );
      }
    });

    test('sends an encrypted pin control without notify and pins locally', () async {
      final core = YapCore(await openBackend());
      const id = '00000000-0000-4000-8000-0000000000f1';
      final gid = uuidBytes(id);
      final alice = core.deviceNew('alice/a');
      final bob = core.deviceNew('bob/b');
      core.convCreate(alice, gid);
      final added = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
      core.convJoin(bob, added.welcome);

      final api = _PinApi();
      final app = YapApp(
        core: core,
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:9',
      );
      app.username = 'alice';
      app.api = api;
      app.debugSetDevice(alice);
      app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 5)));
      final c = Conversation(
        id: id,
        peer: 'bob',
        state: ConversationState.joined,
        messages: [_text(42, sender: 'bob', text: 'pin me')],
      );
      app.debugAddConversation(c);

      await app.setMessagePinned(id, 42, true);
      expect(api.posts, hasLength(1));
      expect(api.posts.single.notify, isFalse);
      final opened = core.convDecrypt(bob, gid, api.posts.single.data);
      final payload = jsonDecode(utf8.decode(opened.plaintext)) as Map<String, dynamic>;
      expect(payload['body'], '');
      expect(payload['ctl'], 'pin');
      expect(payload['cd'], {'t': 42, 'on': true});
      expect(c.messageAt(42)!.pinned, isTrue);
      expect(app.pinnedMessages(id).map((m) => m.seq), [42]);

      await app.setMessagePinned(id, 42, false);
      expect(api.posts, hasLength(2));
      final openedOff = core.convDecrypt(bob, gid, api.posts.last.data);
      final off = jsonDecode(utf8.decode(openedOff.plaintext)) as Map<String, dynamic>;
      expect(off['ctl'], 'pin');
      expect(off['cd'], {'t': 42, 'on': false});
      expect(c.messageAt(42)!.pinned, isFalse);
      expect(app.pinnedMessages(id), isEmpty);
    });
  });
}

class _PinApi implements ApiClient {
  final posts = <({Uint8List data, bool notify})>[];
  int _seq = 100;

  @override
  Future<int> postMessage(
    String id,
    int kind,
    Uint8List data, {
    bool notify = false,
    int? baseSeq,
  }) async {
    posts.add((data: data, notify: notify));
    return _seq++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoBackend implements CoreBackend {
  @override
  Uint8List call(Uint8List request) => throw StateError('no core in this test');

  @override
  Future<Uint8List> callAsync(Uint8List request) async => call(request);
}
