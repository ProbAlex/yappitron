// Blocks with the real core and the real API client, against a small local stand-in for the three
// block routes: the list is kept by the server, and this device hides what a blocked person sent
// (kept, reversible), counts nothing, and survives a restart.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';

Future<HttpServer> blockRoutes(Set<String> blocked) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final path = req.uri.path;
    Map<String, Object?>? body;
    if (req.method == 'GET' && path == '/api/v1/blocks') {
      body = {'blocked': blocked.toList()};
    } else if (path.startsWith('/api/v1/blocks/')) {
      final name = Uri.decodeComponent(
        path.substring('/api/v1/blocks/'.length),
      );
      if (req.method == 'PUT') blocked.add(name);
      if (req.method == 'DELETE') blocked.remove(name);
      body = {};
    }
    req.response
      ..statusCode = body == null ? 404 : 200
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body ?? {'error': 'not found'}));
    await req.response.close();
  });
  return server;
}

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  test('a block is kept by the server, survives a restart, and only hides what the person sent', () async {
    final blocked = <String>{};
    final server = await blockRoutes(blocked);
    addTearDown(() => server.close(force: true));
    final url = 'http://127.0.0.1:${server.port}';

    const id = '00000000-0000-4000-8000-0000000000b1';
    final gid = uuidBytes(id);
    final alice = core.deviceNew('alice/a');
    final bob = core.deviceNew('bob/b');
    core.convCreate(alice, gid);
    core.convJoin(
      bob,
      core.convAddMembers(alice, gid, [core.keyPackage(bob)]).welcome,
    );
    final key = Uint8List.fromList(List.generate(32, (i) => i + 3));
    final store = MemoryStore();

    YapApp appFor() {
      final app = YapApp(core: core, store: store, serverUrl: url)
        ..username = 'alice';
      app.debugSetDevice(alice);
      app.debugSetLocalKey(key);
      return app;
    }

    final app = appFor();
    app.debugAddConversation(
      Conversation(id: id, peer: 'bob', state: ConversationState.joined),
    );
    await app.blockUser('bob');
    expect(app.isBlocked('bob'), isTrue);
    expect(app.blockedUsernames, {'bob'});
    expect(blocked, {'bob'}, reason: 'the server has it');

    // Bob writes while blocked: kept, not shown in previews, not counted.
    await app.debugApplyLogEntry(
      id,
      1,
      core.convEncrypt(
        bob,
        gid,
        Uint8List.fromList(
          utf8.encode(jsonEncode({'ts': 1800000000000, 'body': 'hello'})),
        ),
      ),
    );
    final c = app.conversation(id)!;
    expect(c.messages, hasLength(1), reason: 'kept');
    expect(app.isHiddenFromBlocked(c.messages.single), isTrue);
    expect(c.unread, 0);
    expect(lastVisibleMessage(c, blocked: app.blockedUsernames), isNull);

    // A restart loads the list from the server, and the same messages stay hidden.
    final restarted = appFor();
    restarted.debugAddConversation(
      Conversation(id: id, peer: 'bob', state: ConversationState.joined)
        ..addMessage(c.messages.single),
    );
    await restarted.refreshBlocks();
    expect(restarted.isBlocked('bob'), isTrue);
    expect(restarted.conversation(id)!.messages.single.text, 'hello');
    expect(
      lastVisibleMessage(
        restarted.conversation(id)!,
        blocked: restarted.blockedUsernames,
      ),
      isNull,
    );

    // Unblocking shows them again: nothing was removed.
    await restarted.unblockUser('bob');
    expect(restarted.isBlocked('bob'), isFalse);
    expect(blocked, isEmpty);
    expect(
      lastVisibleMessage(
        restarted.conversation(id)!,
        blocked: restarted.blockedUsernames,
      )!.text,
      'hello',
    );
  });

  test(
    'blocking a person whose request is waiting declines it here too',
    () async {
      final server = await blockRoutes(<String>{});
      addTearDown(() => server.close(force: true));
      final app =
          YapApp(
              core: core,
              store: MemoryStore(),
              serverUrl: 'http://127.0.0.1:${server.port}',
            )
            ..username = 'alice'
            ..debugSetLocalKey(Uint8List(32));
      app.debugAddConversation(
        Conversation(
          id: 'req',
          peer: 'mallory',
          state: ConversationState.invited,
        ),
      );
      await app.blockUser('mallory');
      expect(app.conversation('req'), isNull);
    },
  );
}
