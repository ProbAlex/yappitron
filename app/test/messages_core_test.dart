// Message controls (retract, edit, react) and replies, from state to screen-free checks: the rules
// in message_controls.dart with plain conversations, then the same rules through the real core over
// FFI, as a peer's encrypted messages arrive from the log and from the history archive. Run with:
//   flutter test test/messages_core_test.dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/message_controls.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/strings/chat.dart';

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
  int? rp,
}) => ChatMessage(
  seq: seq,
  mine: sender == 'me',
  time: at ?? _t0,
  text: text,
  sender: sender,
  rp: rp,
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

/// The parts of a message that the UI shows, for comparing two copies of a chat.
List<Object?> _shown(Conversation c) => [
  for (final m in c.messages)
    [
      m.seq,
      m.text,
      m.retracted,
      m.edited,
      m.rp,
      m.reactions,
      m.previews.length,
      m.attachments.length,
    ],
];

void main() {
  group('controls on plain conversations', () {
    test('a retract from the author removes the text and shows the line', () {
      final c = _chat(messages: [_text(3)]);
      applyMessageControl(c, _ctl(4, 'bo', 'retract', {'t': 3}));
      final m = c.messageAt(3)!;
      expect(m.retracted, isTrue);
      expect(m.text, '');
      expect(m.summary, ChatStrings.deleted);
    });

    test('a retract that arrives before its target still hides it when the target arrives', () {
      final c = _chat();
      applyMessageControl(c, _ctl(4, 'bo', 'retract', {'t': 3}));
      expect(
        c.messages,
        isEmpty,
        reason: 'a control is never shown as a message',
      );
      c.addMessage(_text(3));
      expect(c.messageAt(3)!.retracted, isTrue);
      expect(c.messageAt(3)!.text, '');
    });

    test('a retract from anyone but the author is ignored, before and after the target arrives', () {
      final late = _chat();
      applyMessageControl(late, _ctl(4, 'cy', 'retract', {'t': 3}));
      late.addMessage(_text(3));
      expect(late.messageAt(3)!.retracted, isFalse);

      final early = _chat(messages: [_text(3)]);
      applyMessageControl(early, _ctl(4, 'cy', 'retract', {'t': 3}));
      expect(early.messageAt(3)!.retracted, isFalse);
      expect(early.messageAt(3)!.text, 'hello');
    });

    test(
      'an edit before its original shows the edited text, and is marked edited',
      () {
        final c = _chat();
        applyMessageControl(
          c,
          _ctl(4, 'bo', 'edit', {
            't': 3,
            'b': 'fixed',
          }, at: _t0.add(const Duration(seconds: 9))),
        );
        c.addMessage(_text(3, text: 'helo'));
        expect(c.messageAt(3)!.text, 'fixed');
        expect(c.messageAt(3)!.edited, isTrue);
      },
    );

    test('the highest edit seq wins, whatever the order of arrival', () {
      final a = _chat(messages: [_text(3)]);
      applyMessageControl(a, _ctl(5, 'bo', 'edit', {'t': 3, 'b': 'second'}));
      applyMessageControl(a, _ctl(4, 'bo', 'edit', {'t': 3, 'b': 'first'}));
      expect(a.messageAt(3)!.text, 'second');

      final b = _chat(messages: [_text(3)]);
      applyMessageControl(b, _ctl(4, 'bo', 'edit', {'t': 3, 'b': 'first'}));
      applyMessageControl(b, _ctl(5, 'bo', 'edit', {'t': 3, 'b': 'second'}));
      expect(b.messageAt(3)!.text, 'second');
    });

    test(
      'an edit from someone else is ignored, even when it is the newest',
      () {
        final c = _chat(messages: [_text(3)]);
        applyMessageControl(
          c,
          _ctl(4, 'cy', 'edit', {'t': 3, 'b': 'mine now'}),
        );
        applyMessageControl(c, _ctl(5, 'bo', 'edit', {'t': 3, 'b': 'ok'}));
        expect(c.messageAt(3)!.text, 'ok');
      },
    );

    test('an edit outside the 900 second window is ignored, and a valid one still applies', () {
      final c = _chat(messages: [_text(3)]);
      applyMessageControl(
        c,
        _ctl(4, 'bo', 'edit', {
          't': 3,
          'b': 'too late',
        }, at: _t0.add(const Duration(seconds: 901))),
      );
      expect(c.messageAt(3)!.text, 'hello');
      expect(c.messageAt(3)!.edited, isFalse);

      applyMessageControl(
        c,
        _ctl(5, 'bo', 'edit', {
          't': 3,
          'b': 'in time',
        }, at: _t0.add(const Duration(seconds: 900))),
      );
      expect(c.messageAt(3)!.text, 'in time');
    });

    test('an edit drops the link previews of the message', () {
      final c = _chat(
        messages: [
          ChatMessage(
            seq: 3,
            mine: false,
            time: _t0,
            text: 'see https://example.test',
            sender: 'bo',
            previews: [
              LinkPreview(url: 'https://example.test', title: 'Example'),
            ],
          ),
        ],
      );
      applyMessageControl(
        c,
        _ctl(4, 'bo', 'edit', {'t': 3, 'b': 'see the link'}),
      );
      expect(c.messageAt(3)!.previews, isEmpty);
    });

    test('a retract clears the reply link too, and an expiring message still expires', () {
      final c = _chat(
        messages: [
          ChatMessage(
            seq: 3,
            mine: false,
            time: _t0,
            text: 'a reply',
            sender: 'bo',
            rp: 1,
            ex: 60,
          ),
        ],
      );
      applyMessageControl(c, _ctl(4, 'bo', 'retract', {'t': 3}));
      final m = c.messageAt(3)!;
      expect(m.rp, isNull);
      expect(
        m.expiresAt,
        _t0.add(const Duration(seconds: 60)),
        reason: 'a deleted message expires on the same timer',
      );
    });

    test('reactions: one per person, replaced by a newer one, removed with on: false', () {
      final c = _chat(messages: [_text(3)]);
      applyMessageControl(
        c,
        _ctl(4, 'cy', 'react', {'t': 3, 'e': '👍', 'on': true}),
      );
      applyMessageControl(
        c,
        _ctl(5, 'cy', 'react', {'t': 3, 'e': '❤️', 'on': true}),
      );
      expect(c.messageAt(3)!.reactions, {'cy': '❤️'});
      applyMessageControl(
        c,
        _ctl(6, 'cy', 'react', {'t': 3, 'e': '❤️', 'on': false}),
      );
      expect(c.messageAt(3)!.reactions, isEmpty);
    });

    test('reactions by two people both show, and a late older control does not undo a newer one', () {
      final c = _chat(messages: [_text(3)]);
      applyMessageControl(
        c,
        _ctl(7, 'cy', 'react', {'t': 3, 'e': '😂', 'on': false}),
      );
      applyMessageControl(
        c,
        _ctl(5, 'cy', 'react', {'t': 3, 'e': '👍', 'on': true}),
      );
      applyMessageControl(
        c,
        _ctl(6, 'di', 'react', {'t': 3, 'e': '🎉', 'on': true}),
      );
      expect(c.messageAt(3)!.reactions, {
        'di': '🎉',
      }, reason: 'cy removed theirs at seq 7; the seq 5 reaction is stale');
    });

    test(
      'a reaction never changes the unread count or adds a line to the chat',
      () {
        final c = _chat(messages: [_text(3)]);
        c.unread = 1;
        applyMessageControl(
          c,
          _ctl(4, 'cy', 'react', {'t': 3, 'e': '👍', 'on': true}),
        );
        expect(c.unread, 1);
        expect(c.messages.length, 1);
      },
    );

    test('malformed controls change nothing', () {
      final c = _chat(messages: [_text(3)]);
      final bad = <ChatMessage>[
        _ctl(4, 'bo', 'retract', {'t': '3'}),
        _ctl(5, 'bo', 'retract', {'t': 0}),
        _ctl(6, 'bo', 'retract', {'t': 3.0}),
        _ctl(7, 'bo', 'retract', {}),
        _ctl(8, 'bo', 'edit', {'t': 3, 'b': 42}),
        _ctl(9, 'bo', 'react', {'t': 3, 'e': '', 'on': true}),
        _ctl(10, 'bo', 'react', {'t': 3, 'e': 'x' * 17, 'on': true}),
        _ctl(11, 'bo', 'react', {'t': 3, 'e': '👍', 'on': 'yes'}),
        _ctl(12, 'bo', 'react', {'t': 3, 'e': 'two words', 'on': true}),
        _ctl(13, '', 'retract', {'t': 3}),
      ];
      for (final m in bad) {
        applyMessageControl(c, m);
      }
      expect(c.messageAt(3)!.retracted, isFalse);
      expect(c.messageAt(3)!.text, 'hello');
      expect(c.messageAt(3)!.reactions, isEmpty);
    });

    test('an edit longer than the message limit is cut, without splitting a character', () {
      final c = _chat(messages: [_text(3)]);
      final long = '${'a' * (maxMessageChars - 1)}😀';
      applyMessageControl(c, _ctl(4, 'bo', 'edit', {'t': 3, 'b': long}));
      expect(c.messageAt(3)!.text.length, maxMessageChars - 1);
      expect(c.messageAt(3)!.text.runes.last, 'a'.codeUnitAt(0));
    });

    test('a control from an unknown kind is ignored and shows nothing', () {
      final c = _chat(messages: [_text(3)]);
      final returned = applyMessageControl(
        c,
        _ctl(4, 'bo', 'future-kind', {'t': 3}),
      );
      expect(returned, isEmpty);
      expect(c.messages.length, 1);
      expect(c.messageAt(3)!.text, 'hello');
    });

    test(
      'the retracted attachments are reported so their cached bytes can go',
      () {
        final c = _chat(
          messages: [
            ChatMessage(
              seq: 3,
              mine: false,
              time: _t0,
              text: '',
              sender: 'bo',
              attachments: [
                Attachment(
                  id: 'blob-1',
                  key: Uint8List(32),
                  name: 'a.png',
                  mime: 'image/png',
                  size: 4,
                ),
              ],
            ),
          ],
        );
        final gone = applyMessageControl(c, _ctl(4, 'bo', 'retract', {'t': 3}));
        expect(gone, ['blob-1']);
        expect(c.messageAt(3)!.attachments, isEmpty);
      },
    );
  });

  group('stored records', () {
    test('a message keeps its reply, edit, deletion and reactions through a JSON round trip', () {
      final m = ChatMessage(
        seq: 9,
        mine: false,
        time: _t0,
        text: 'edited text',
        sender: 'bo',
        rp: 4,
        edited: true,
        reactions: {'cy': '👍'},
      );
      final back = ChatMessage.fromJson(
        jsonDecode(jsonEncode(m.toJson())) as Map<String, dynamic>,
      );
      expect(back.rp, 4);
      expect(back.edited, isTrue);
      expect(back.retracted, isFalse);
      expect(back.reactions, {'cy': '👍'});
    });

    test('a plain message stores none of the new keys', () {
      final j = _text(2).toJson();
      expect(j.containsKey('rp'), isFalse);
      expect(j.containsKey('ed'), isFalse);
      expect(j.containsKey('rt'), isFalse);
      expect(j.containsKey('rx'), isFalse);
    });

    test('a control still waiting for its target survives a restart and applies when the target comes', () {
      final c = _chat();
      applyMessageControl(c, _ctl(4, 'bo', 'retract', {'t': 3}));
      applyMessageControl(
        c,
        _ctl(5, 'bo', 'edit', {
          't': 2,
          'b': 'changed',
        }, at: _t0.add(const Duration(seconds: 2))),
      );
      applyMessageControl(
        c,
        _ctl(6, 'cy', 'react', {'t': 2, 'e': '👍', 'on': true}),
      );
      final back = Conversation.fromMeta(
        jsonDecode(jsonEncode(c.metaJson())) as Map<String, dynamic>,
      );
      back.addMessage(_text(2));
      back.addMessage(_text(3));
      expect(back.messageAt(2)!.text, 'changed');
      expect(back.messageAt(2)!.reactions, {'cy': '👍'});
      expect(back.messageAt(3)!.retracted, isTrue);
    });

    test('a retracted message stored by an older client keeps no text', () {
      final j = _text(3).toJson()..['rt'] = true;
      final m = ChatMessage.fromJson(j);
      expect(m.retracted, isTrue);
      expect(m.summary, ChatStrings.deleted);
    });
  });

  group('send-side rules', () {
    test('an edit is allowed for 15 minutes after sending, and only for my own message', () {
      final app = YapApp(
        core: YapCore(_NoBackend()),
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:1',
      );
      final mine = ChatMessage(
        seq: 2,
        mine: true,
        time: _t0,
        text: 'hi',
        sender: 'me',
      );
      expect(
        app.canEdit(mine, now: _t0.add(const Duration(minutes: 15))),
        isTrue,
      );
      expect(
        app.canEdit(
          mine,
          now: _t0.add(const Duration(minutes: 15, seconds: 1)),
        ),
        isFalse,
      );
      expect(app.canEdit(_text(2), now: _t0), isFalse, reason: 'not mine');
    });

    test('undo is open for 5 seconds after sending, for my own ordinary message only', () {
      final app = YapApp(
        core: YapCore(_NoBackend()),
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:1',
      );
      final mine = ChatMessage(
        seq: 2,
        mine: true,
        time: _t0,
        text: 'hi',
        sender: 'me',
      );
      expect(
        app.canUndo(mine, now: _t0.add(const Duration(seconds: 4))),
        isTrue,
      );
      expect(
        app.canUndo(mine, now: _t0.add(const Duration(seconds: 5))),
        isFalse,
      );
      final reaction = _ctl(3, 'me', 'react', {'t': 2, 'e': '👍', 'on': true});
      expect(
        app.canUndo(
          ChatMessage(
            seq: 3,
            mine: true,
            time: _t0,
            text: '',
            sender: 'me',
            ctl: reaction.ctl,
          ),
        ),
        isFalse,
      );
    });

    test('copy gives the text, or nothing once deleted', () {
      final app = YapApp(
        core: YapCore(_NoBackend()),
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:1',
      );
      expect(app.copyableText(_text(2)), 'hello');
      final gone = _text(3)..retracted = true;
      expect(app.copyableText(gone), isNull);
    });
  });

  group('over the real core (MLS, FFI)', () {
    late YapCore core;
    setUpAll(() async {
      core = YapCore(await openBackend());
    });

    /// A group of [names] on real devices. Feeds encrypted messages to [app] (the device of
    /// [me]) from the log, one after another, and archive rows too.
    Future<
      ({
        Map<String, int> dev,
        Uint8List gid,
        String convId,
        YapApp app,
        Future<int> Function(String, Map<String, dynamic>) send,
      })
    >
    group3({
      required String me,
      required List<String> names,
      bool asGroup = false,
    }) async {
      final convId = newUuid();
      final gid = uuidBytes(convId);
      final dev = <String, int>{
        for (final n in names) n: core.deviceNew('$n/${n[0]}1'),
      };
      // The first name creates the group; each later one is added and the others apply the commit.
      final creator = dev[names.first]!;
      core.convCreate(creator, gid);
      for (var i = 1; i < names.length; i++) {
        final added = core.convAddMembers(creator, gid, [
          core.keyPackage(dev[names[i]]!),
        ]);
        core.convJoin(dev[names[i]]!, added.welcome);
        for (var j = 1; j < i; j++) {
          core.convApplyCommit(dev[names[j]]!, gid, added.commit);
        }
      }
      final app = YapApp(
        core: core,
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:1',
      );
      app.debugSetDevice(dev[me]!);
      await app.debugActAs(me);
      app.debugAddConversation(
        Conversation(
          id: convId,
          peer: names.where((n) => n != me).join(', '),
          state: ConversationState.joined,
          kind: asGroup ? 'group' : 'dm',
        ),
      );
      var seq = 1;
      Future<int> send(String from, Map<String, dynamic> payload) async {
        final ct = core.convEncrypt(
          dev[from]!,
          gid,
          Uint8List.fromList(utf8.encode(jsonEncode(payload))),
        );
        final s = seq++;
        await app.debugApplyLogEntry(convId, s, ct);
        return s;
      }

      return (dev: dev, gid: gid, convId: convId, app: app, send: send);
    }

    Map<String, dynamic> chat(String body, {int? rp, int? ts}) => {
      'v': 2,
      'ts': ts ?? _t0.millisecondsSinceEpoch,
      'body': body,
      if (rp != null) 'rp': {'s': rp},
    };

    Map<String, dynamic> control(
      String ctl,
      Map<String, dynamic> cd, {
      int? ts,
    }) => {
      'v': 2,
      'ts': ts ?? _t0.millisecondsSinceEpoch,
      'body': '',
      'ctl': ctl,
      'cd': cd,
    };

    test('a reply keeps the number of the message it quotes, through the log and a restart', () async {
      final g = await group3(me: 'alice', names: ['alice', 'bob']);
      final first = await g.send('bob', chat('first'));
      final reply = await g.send('bob', chat('an answer', rp: first));
      final m = g.app.conversation(g.convId)!.messageAt(reply)!;
      expect(m.rp, first);
      expect(m.text, 'an answer');
      final restored = ChatMessage.fromJson(
        jsonDecode(jsonEncode(m.toJson())) as Map<String, dynamic>,
      );
      expect(restored.rp, first);
    });

    test('a peer retracts their message: the text goes, the line stays, and nothing is counted unread', () async {
      final g = await group3(me: 'alice', names: ['alice', 'bob']);
      final seq = await g.send('bob', chat('secret'));
      final c = g.app.conversation(g.convId)!;
      expect(c.unread, 1);
      await g.send('bob', control('retract', {'t': seq}));
      final m = c.messageAt(seq)!;
      expect(m.retracted, isTrue);
      expect(m.text, '');
      expect(
        c.unread,
        1,
        reason: 'the control is not counted, and the message was counted once',
      );
      expect(c.messages.length, 1);
    });

    test(
      'a retract from the wrong person, over the real core, is ignored',
      () async {
        final g = await group3(
          me: 'alice',
          names: ['alice', 'bob', 'carol'],
          asGroup: true,
        );
        final seq = await g.send('bob', chat('from bob'));
        await g.send('carol', control('retract', {'t': seq}));
        await g.send(
          'carol',
          control('edit', {'t': seq, 'b': 'carol was here'}),
        );
        final m = g.app.conversation(g.convId)!.messageAt(seq)!;
        expect(m.retracted, isFalse);
        expect(m.text, 'from bob');
      },
    );

    test('reactions in a group: two people react, one changes theirs, and the chat is unchanged', () async {
      final g = await group3(
        me: 'alice',
        names: ['alice', 'bob', 'carol'],
        asGroup: true,
      );
      final seq = await g.send('bob', chat('lunch?'));
      final c = g.app.conversation(g.convId)!;
      await g.send('bob', control('react', {'t': seq, 'e': '👍', 'on': true}));
      await g.send(
        'carol',
        control('react', {'t': seq, 'e': '😂', 'on': true}),
      );
      expect(c.messageAt(seq)!.reactions, {'bob': '👍', 'carol': '😂'});
      await g.send('bob', control('react', {'t': seq, 'e': '🌮', 'on': true}));
      expect(c.messageAt(seq)!.reactions, {'bob': '🌮', 'carol': '😂'});
      await g.send(
        'carol',
        control('react', {'t': seq, 'e': '😂', 'on': false}),
      );
      expect(c.messageAt(seq)!.reactions, {'bob': '🌮'});
      expect(c.unread, 1, reason: 'only the chat message was counted');
    });

    test('an unknown control kind from a newer app is ignored: no line, no unread, no state', () async {
      final g = await group3(me: 'alice', names: ['alice', 'bob']);
      final seq = await g.send('bob', chat('hi'));
      final c = g.app.conversation(g.convId)!;
      await g.send(
        'bob',
        control('some-future-kind', {'t': seq, 'e': '👍', 'on': true}),
      );
      expect(c.messages.length, 1);
      expect(c.unread, 1);
      expect(c.messageAt(seq)!.reactions, isEmpty);
    });

    test(
      'an edit that arrives in the log is applied and marked edited',
      () async {
        final g = await group3(me: 'alice', names: ['alice', 'bob']);
        final seq = await g.send('bob', chat('helo'));
        await g.send('bob', control('edit', {'t': seq, 'b': 'hello'}));
        final m = g.app.conversation(g.convId)!.messageAt(seq)!;
        expect(m.text, 'hello');
        expect(m.edited, isTrue);
      },
    );

    test('the archive replays to the same chat, in any order and twice', () async {
      // The rows a device that was not there would read: the message and every control on it, as
      // the archive stores them (sequence number, then the row before sealing).
      final rows = <(int, Map<String, dynamic>)>[];
      void archive(ChatMessage m) => rows.add((
        m.seq,
        jsonDecode(jsonEncode(YapAppArchive.archiveRow(m)))
            as Map<String, dynamic>,
      ));
      archive(_text(10, sender: 'bob', text: 'original', at: _t0, rp: 4));
      archive(
        _ctl(11, 'bob', 'edit', {
          't': 10,
          'b': 'edited once',
        }, at: _t0.add(const Duration(seconds: 3))),
      );
      archive(
        _ctl(12, 'bob', 'edit', {
          't': 10,
          'b': 'edited twice',
        }, at: _t0.add(const Duration(seconds: 5))),
      );
      archive(_ctl(13, 'carol', 'react', {'t': 10, 'e': '👍', 'on': true}));
      archive(_text(14, sender: 'bob', text: 'gone soon', at: _t0));
      archive(_ctl(15, 'bob', 'retract', {'t': 14}));
      archive(_ctl(16, 'carol', 'react', {'t': 10, 'e': '🎉', 'on': true}));
      archive(_ctl(17, 'bob', 'react', {'t': 10, 'e': '👍', 'on': true}));

      YapApp appWith(String name) {
        final app = YapApp(
          core: core,
          store: MemoryStore(),
          serverUrl: 'http://127.0.0.1:1',
        );
        app.debugAddConversation(
          Conversation(
            id: 'arch',
            peer: 'bob',
            state: ConversationState.joined,
          ),
        );
        return app;
      }

      final inOrder = appWith('alice');
      for (final (seq, row) in rows) {
        inOrder.debugApplyArchiveRow('arch', seq, row);
      }
      // The same rows, reversed, and then all of them twice.
      final reversed = appWith('alice');
      for (final (seq, row) in rows.reversed) {
        reversed.debugApplyArchiveRow('arch', seq, row);
      }
      final replayedTwice = appWith('alice');
      for (var pass = 0; pass < 2; pass++) {
        for (final (seq, row) in rows) {
          replayedTwice.debugApplyArchiveRow('arch', seq, row);
        }
      }
      final a = inOrder.conversation('arch')!;
      expect(a.messageAt(10)!.text, 'edited twice');
      expect(a.messageAt(10)!.edited, isTrue);
      expect(a.messageAt(10)!.reactions, {'carol': '🎉', 'bob': '👍'});
      expect(a.messageAt(10)!.rp, 4);
      expect(a.messageAt(14)!.retracted, isTrue);
      expect(a.messages.length, 2, reason: 'controls are not messages');
      expect(_shown(reversed.conversation('arch')!), _shown(a));
      expect(_shown(replayedTwice.conversation('arch')!), _shown(a));
    });
  });
}

/// Stands in for the core where a test never calls it.
class _NoBackend implements CoreBackend {
  @override
  Uint8List call(Uint8List request) => throw StateError('no core in this test');

  @override
  Future<Uint8List> callAsync(Uint8List request) async => call(request);
}
