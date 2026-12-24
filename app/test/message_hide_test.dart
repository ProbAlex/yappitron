// "Delete for me" on a message: it leaves this device, its archive row is deleted on the server, and
// the hidden sequence number survives a restart so that a log replay or an archive import cannot
// bring it back. Other devices keep their copy until they delete it themselves. Uses the real core
// over FFI (see chat_actions_test.dart for the same setup).

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';

/// Records the archive deletions that the app asks for; nothing else is needed here.
class _ArchiveApi implements ApiClient {
  _ArchiveApi({this.fail = false});
  final bool fail;
  final deletes = <({String conv, List<int> seqs})>[];

  @override
  Future<void> deleteArchive(String conversation, List<int> seqs) async {
    if (fail) throw ApiException(500, 'down');
    deletes.add((conv: conversation, seqs: seqs));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  group('delete for me', () {
    const id = '00000000-0000-4000-8000-0000000000d1';
    final gid = uuidBytes(id);
    late int alice, aliceNewDevice, bob;
    final key = Uint8List.fromList(List.generate(32, (i) => i + 11));
    final t0 = DateTime.fromMillisecondsSinceEpoch(1800000000000);

    setUp(() {
      alice = core.deviceNew('alice/a');
      aliceNewDevice = core.deviceNew('alice/a2');
      bob = core.deviceNew('bob/b');
      core.convCreate(alice, gid);
      final add = core.convAddMembers(alice, gid, [core.keyPackage(bob), core.keyPackage(aliceNewDevice)]);
      core.convJoin(bob, add.welcome);
      core.convJoin(aliceNewDevice, add.welcome);
    });

    Uint8List fromBob(String body, int at) =>
        core.convEncrypt(bob, gid, Uint8List.fromList(utf8.encode(jsonEncode({'ts': at, 'body': body}))));

    YapApp appFor(int device, {MemoryStore? store, _ArchiveApi? api}) {
      final app = YapApp(core: core, store: store ?? MemoryStore(), serverUrl: 'http://127.0.0.1:9');
      app.api = api ?? _ArchiveApi();
      app.username = 'alice';
      app.debugSetDevice(device);
      app.debugSetLocalKey(key);
      app.debugAddConversation(Conversation(id: id, peer: 'bob', state: ConversationState.joined));
      return app;
    }

    Future<void> receive(YapApp app, int seq, String body) =>
        app.debugApplyLogEntry(id, seq, fromBob(body, t0.millisecondsSinceEpoch));

    List<String> texts(YapApp app) => [for (final m in app.conversation(id)!.messages) m.text];

    test('the message leaves this device at once, the others stay, and the archive row is deleted', () async {
      final api = _ArchiveApi();
      final app = appFor(alice, api: api);
      await receive(app, 1, 'one');
      await receive(app, 2, 'two');
      await receive(app, 3, 'three');

      await app.deleteMessageForMe(id, 2);

      expect(texts(app), ['one', 'three']);
      expect(api.deletes.single.conv, id);
      expect(api.deletes.single.seqs, [2]);
      expect(app.conversation(id)!.isHiddenSeq(2), isTrue);
    });

    test('a failed archive delete leaves the message where it was', () async {
      final app = appFor(alice, api: _ArchiveApi(fail: true));
      await receive(app, 1, 'one');
      await expectLater(app.deleteMessageForMe(id, 1), throwsA(isA<ApiException>()));
      expect(texts(app), ['one']);
      expect(app.conversation(id)!.isHiddenSeq(1), isFalse);
    });

    test('a replayed log entry does not bring the message back, even after a restart', () async {
      final store = MemoryStore();
      final app = appFor(alice, store: store);
      await receive(app, 1, 'one');
      await receive(app, 2, 'secret');
      await app.deleteMessageForMe(id, 2);

      // A restart: the stored chats are read again, and the log position is rewound as if the
      // device had to replay the whole log.
      final again = appFor(alice, store: store);
      await again.debugReloadLocal();
      expect(texts(again), ['one'], reason: 'still hidden after a restart');
      again.conversation(id)!.lastSeq = 0;
      await again.debugApplyLogEntry(id, 1, fromBob('one', t0.millisecondsSinceEpoch));
      await receive(again, 2, 'secret');
      expect(texts(again), ['one']);
      expect(again.conversation(id)!.lastSeq, 2, reason: 'the log position still moves on');
    });

    test('an archive row for a hidden message is not imported again', () async {
      final store = MemoryStore();
      final app = appFor(alice, store: store);
      await receive(app, 1, 'one');
      await receive(app, 2, 'secret');
      await app.deleteMessageForMe(id, 2);

      final again = appFor(alice, store: store);
      await again.debugReloadLocal();
      again.debugApplyArchiveRow(id, 2, {'f': 'them', 'u': 'bob', 't': t0.millisecondsSinceEpoch, 'x': 'secret'});
      expect(texts(again), ['one']);
    });

    test('the other device keeps the message until it deletes it itself', () async {
      final mine = appFor(alice);
      final other = appFor(aliceNewDevice);
      for (final app in [mine, other]) {
        await receive(app, 1, 'one');
        await receive(app, 2, 'shared');
      }

      await mine.deleteMessageForMe(id, 2);
      expect(texts(mine), ['one']);
      expect(texts(other), ['one', 'shared'], reason: 'untouched by the other device');

      await other.deleteMessageForMe(id, 2);
      expect(texts(other), ['one']);
    });

    test('hidden sequence numbers and the rest of the chat are stored in its meta', () async {
      final app = appFor(alice);
      await receive(app, 1, 'one');
      await receive(app, 2, 'two');
      await app.deleteMessageForMe(id, 1);
      final meta = app.conversation(id)!.metaJson();
      expect(meta['hid'], [1]);
      final back = Conversation.fromMeta(Map<String, dynamic>.from(meta));
      expect(back.isHiddenSeq(1), isTrue);
      expect(back.isHiddenSeq(2), isFalse);
    });

    test('deleting a message twice is harmless', () async {
      final api = _ArchiveApi();
      final app = appFor(alice, api: api);
      await receive(app, 1, 'one');
      await app.deleteMessageForMe(id, 1);
      await app.deleteMessageForMe(id, 1);
      expect(texts(app), isEmpty);
    });
  });
}
