// What this device sends for message actions (reply, react, edit, retract, undo send), checked on
// the wire: a local stub server records each request, and the other member's real core decrypts
// what was posted. No Postgres or Docker needed. Run with:
//   flutter test test/messages_wire_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';

class _Recorded {
  _Recorded(this.method, this.path, this.body);
  final String method;
  final String path;
  final Map<String, dynamic> body;
}

/// A stand-in for the server's message, archive and blob routes. Every POST to a conversation's
/// messages gets the next sequence number.
class _StubServer {
  late final HttpServer _server;
  final requests = <_Recorded>[];
  int _nextSeq = 1;

  String get url => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((req) async {
      final text = await utf8.decoder.bind(req).join();
      final body = text.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(text) as Map<String, dynamic>;
      requests.add(_Recorded(req.method, req.uri.path, body));
      final isPost = req.method == 'POST' && req.uri.path.endsWith('/messages');
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(isPost ? {'seq': _nextSeq++} : <String, dynamic>{}));
      await req.response.close();
    });
  }

  Future<void> stop() => _server.close(force: true);

  /// The bodies of the messages posted to conversation [id], in order.
  List<Map<String, dynamic>> posted(String id) => [
    for (final r in requests)
      if (r.method == 'POST' && r.path == '/api/v1/conversations/$id/messages')
        r.body,
  ];

  /// Wait until a request matching [test] has arrived (deletes are sent in the background).
  Future<_Recorded> waitFor(bool Function(_Recorded) test) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (true) {
      for (final r in requests) {
        if (test(r)) {
          return r;
        }
      }
      if (DateTime.now().isAfter(deadline)) {
        fail('no matching request was sent');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }
}

void main() {
  late YapCore core;
  late _StubServer server;
  final convId = newUuid();

  late int alice;
  late int bob;

  setUpAll(() async {
    core = YapCore(await openBackend());
    server = _StubServer();
    await server.start();
    alice = core.deviceNew('alice/a1');
    bob = core.deviceNew('bob/b1');
    final gid = uuidBytes(convId);
    core.convCreate(alice, gid);
    final added = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
    core.convJoin(bob, added.welcome);
  });

  tearDownAll(() => server.stop());

  /// A signed-in app for alice on her device, with the chat [convId] (a direct chat with bob).
  Future<YapApp> aliceApp() async {
    final app = YapApp(core: core, store: MemoryStore(), serverUrl: server.url);
    app.debugSetDevice(alice);
    await app.debugActAs('alice');
    app.debugAddConversation(
      Conversation(id: convId, peer: 'bob', state: ConversationState.joined),
    );
    return app;
  }

  /// What bob's device reads from one posted message.
  Map<String, dynamic> readByBob(Map<String, dynamic> post) {
    final ct = b64d(post['data'] as String);
    final out = core.convDecrypt(bob, uuidBytes(convId), ct);
    expect(out.sender.split('/').first, 'alice');
    return jsonDecode(utf8.decode(out.plaintext)) as Map<String, dynamic>;
  }

  test('a reply is posted with rp, notifies, and the quoted number survives on bob\'s side', () async {
    final app = await aliceApp();
    final c = app.conversation(convId)!;
    final before = server.posted(convId).length;
    await app.sendMessage(c, '  an answer ', replyToSeq: 41);
    final post = server.posted(convId).skip(before).single;
    expect(post['notify'], isTrue, reason: 'ordinary messages may notify');
    final payload = readByBob(post);
    expect(payload['body'], 'an answer');
    expect(payload['rp'], {'s': 41});
    expect(payload.containsKey('ctl'), isFalse);
    expect(c.last!.text, 'an answer');
    expect(c.last!.rp, 41);
  });

  test('a reaction is a control: no notify, and bob reads who, which emoji, and on', () async {
    final app = await aliceApp();
    final c = app.conversation(convId)!;
    c.addMessage(
      ChatMessage(
        seq: 50,
        mine: true,
        time: DateTime.now(),
        text: 'lunch?',
        sender: 'alice',
      ),
    );
    final before = server.posted(convId).length;
    await app.setReaction(convId, 50, '👍');
    final post = server.posted(convId).skip(before).single;
    expect(post.containsKey('notify'), isFalse);
    final payload = readByBob(post);
    expect(payload['ctl'], 'react');
    expect(payload['cd'], {'t': 50, 'e': '👍', 'on': true});
    expect(c.messageAt(50)!.reactions, {
      'alice': '👍',
    }, reason: 'applied at once on this device');
  });

  test('removing a reaction names the emoji it removes; with none of mine there is nothing to send', () async {
    final app = await aliceApp();
    final c = app.conversation(convId)!;
    c.addMessage(
      ChatMessage(
        seq: 51,
        mine: true,
        time: DateTime.now(),
        text: 'x',
        sender: 'alice',
        reactions: {'alice': '🎉'},
      ),
    );
    final before = server.posted(convId).length;
    await app.setReaction(convId, 51, null);
    final post = server.posted(convId).skip(before).single;
    expect(readByBob(post)['cd'], {'t': 51, 'e': '🎉', 'on': false});
    expect(c.messageAt(51)!.reactions, isEmpty);

    final sent = server.posted(convId).length;
    await app.setReaction(convId, 51, null);
    expect(server.posted(convId).length, sent);
  });

  test('a bad emoji is refused before anything is sent', () async {
    final app = await aliceApp();
    final c = app.conversation(convId)!;
    c.addMessage(
      ChatMessage(
        seq: 52,
        mine: true,
        time: DateTime.now(),
        text: 'x',
        sender: 'alice',
      ),
    );
    final sent = server.posted(convId).length;
    expect(
      () => app.setReaction(convId, 52, 'two words'),
      throwsA(
        isA<MessageActionException>().having(
          (e) => e.failure,
          'failure',
          MessageActionFailure.badEmoji,
        ),
      ),
    );
    expect(server.posted(convId).length, sent);
  });

  test('an edit is posted as the trimmed text, and bob reads it', () async {
    final app = await aliceApp();
    final c = app.conversation(convId)!;
    c.addMessage(
      ChatMessage(
        seq: 60,
        mine: true,
        time: DateTime.now(),
        text: 'helo',
        sender: 'alice',
      ),
    );
    final before = server.posted(convId).length;
    await app.editMessage(convId, 60, '  hello  ');
    final post = server.posted(convId).skip(before).single;
    expect(post.containsKey('notify'), isFalse);
    expect(readByBob(post)['cd'], {'t': 60, 'b': 'hello'});
    expect(c.messageAt(60)!.text, 'hello');
    expect(c.messageAt(60)!.edited, isTrue);
  });

  test('an edit after the window is refused and nothing is sent', () async {
    final app = await aliceApp();
    final c = app.conversation(convId)!;
    c.addMessage(
      ChatMessage(
        seq: 61,
        mine: true,
        time: DateTime.now().subtract(const Duration(minutes: 16)),
        text: 'old',
        sender: 'alice',
      ),
    );
    final sent = server.posted(convId).length;
    await expectLater(
      app.editMessage(convId, 61, 'new'),
      throwsA(
        isA<MessageActionException>().having(
          (e) => e.failure,
          'failure',
          MessageActionFailure.editClosed,
        ),
      ),
    );
    expect(server.posted(convId).length, sent);
    expect(c.messageAt(61)!.text, 'old');
  });

  test('a retract is posted, the files are deleted on the server and the archive copy is removed', () async {
    final app = await aliceApp();
    final c = app.conversation(convId)!;
    c.addMessage(
      ChatMessage(
        seq: 70,
        mine: true,
        time: DateTime.now(),
        text: 'photo',
        sender: 'alice',
        attachments: [
          Attachment(
            id: 'blob-70',
            key: Uint8List(32),
            name: 'a.png',
            mime: 'image/png',
            size: 4,
          ),
        ],
      ),
    );
    final before = server.posted(convId).length;
    await app.retractMessage(convId, 70);
    final post = server.posted(convId).skip(before).single;
    expect(readByBob(post)['cd'], {'t': 70});
    expect(c.messageAt(70)!.retracted, isTrue);
    expect(c.messageAt(70)!.attachments, isEmpty);

    await server.waitFor(
      (r) => r.method == 'DELETE' && r.path == '/api/v1/blobs/blob-70',
    );
    final archive = await server.waitFor(
      (r) => r.method == 'DELETE' && r.path == '/api/v1/archive/$convId',
    );
    expect(archive.body['seqs'], [70]);

    // Retracting again changes nothing.
    final sent = server.posted(convId).length;
    await app.retractMessage(convId, 70);
    expect(server.posted(convId).length, sent);
  });

  test(
    'undo send takes back a message within 5 seconds, and not after',
    () async {
      final app = await aliceApp();
      final c = app.conversation(convId)!;
      await app.sendMessage(c, 'oops');
      final sent = c.last!.seq;
      expect(app.canUndo(c.last!), isTrue);
      await app.undoSend(convId, sent);
      expect(c.messageAt(sent)!.retracted, isTrue);

      c.addMessage(
        ChatMessage(
          seq: 90,
          mine: true,
          time: DateTime.now().subtract(const Duration(seconds: 6)),
          text: 'late',
          sender: 'alice',
        ),
      );
      await expectLater(
        app.undoSend(convId, 90),
        throwsA(
          isA<MessageActionException>().having(
            (e) => e.failure,
            'failure',
            MessageActionFailure.undoClosed,
          ),
        ),
      );
      expect(c.messageAt(90)!.text, 'late');
    },
  );
}
