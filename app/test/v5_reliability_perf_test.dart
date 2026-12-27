// Wave-1 Neon Engineer 2 verification tests:
// - Native worker Isolate off-thread crypto (NativeBackend.callAsync)
// - StorageTransientException recovery without wiping local state + putBytesBatch
// - Multi-tab TabLock conflict detection, loss, and takeOverSession()
// - 409 base_seq retry with epoch catch-up, staged commit durability (pendingCommitHash),
//   Welcome re-join when joinSeq > lastSeq, _advanceOwn persistence, and archive healing of
//   decrypt failures
// - 0ms optimistic instant text send, FIFO outbox, retry/discard, cancel-while-in-flight
// - O(1) messageAt / latestOwnSeq / earliestExpiry, 200-message sharded vault pages + legacy
//   migration, bounded LIFO attachment loader with isStillNeeded & >8MB non-cache, and
//   ANIMEXTS1.0 GIF loop preservation.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/backend_native.dart' as native_backend;
import 'package:yappitron/src/core/codec.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/data/tab_lock.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/attachment_failure.dart';
import 'package:yappitron/src/state/diagnostics.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/receipt_policy.dart';
import 'package:yappitron/src/state/settings.dart';
import 'package:yappitron/src/state/strip_metadata.dart';

class _TrackingStore extends MemoryStore {
  final List<Map<String, Uint8List>> batches = [];
  final List<String> writtenKeys = [];
  final List<String> deletedKeys = [];
  bool throwTransientOnDeviceGet = false;

  @override
  Future<Uint8List?> getBytes(String key) async {
    if (throwTransientOnDeviceGet && key.startsWith('device.')) {
      throw StorageTransientException('IndexedDB timed out for $key');
    }
    return super.getBytes(key);
  }

  @override
  Future<void> putBytes(String key, Uint8List value) async {
    writtenKeys.add(key);
    await super.putBytes(key, value);
  }

  @override
  Future<void> putBytesBatch(Map<String, Uint8List> entries) async {
    batches.add(Map<String, Uint8List>.of(entries));
    await super.putBytesBatch(entries);
  }

  @override
  Future<void> delete(String key) async {
    deletedKeys.add(key);
    await super.delete(key);
  }
}

class _FakeTabLock implements TabLock {
  _FakeTabLock({this.allowAcquire = true});

  bool allowAcquire;
  bool held = false;
  int acquireCalls = 0;
  int takeOverCalls = 0;
  int releaseCalls = 0;
  void Function()? _onLost;

  void simulateLostToOtherTab() {
    held = false;
    _onLost?.call();
  }

  @override
  Future<bool> acquire(String user, {required void Function() onLost}) async {
    acquireCalls++;
    _onLost = onLost;
    if (!allowAcquire) {
      held = false;
      return false;
    }
    held = true;
    return true;
  }

  @override
  Future<bool> takeOver(String user, {required void Function() onLost}) async {
    takeOverCalls++;
    _onLost = onLost;
    allowAcquire = true;
    held = true;
    return true;
  }

  @override
  Future<void> release() async {
    releaseCalls++;
    held = false;
    _onLost = null;
  }

  @override
  void dispose() {
    held = false;
    _onLost = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late CoreBackend backend;
  late YapCore core;
  setUpAll(() async {
    backend = await openBackend();
    core = YapCore(backend);
  });
  tearDownAll(() => core.dispose());

  ({YapApp app, int alice, int bob, String convId, Uint8List gid, _TrackingStore store}) makePair() {
    final convId = newUuid();
    final gid = uuidBytes(convId);
    final alice = core.deviceNew('alice/a1');
    final bob = core.deviceNew('bob/b1');
    core.convCreate(alice, gid);
    final added = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
    core.convJoin(bob, added.welcome);

    final store = _TrackingStore();
    final app = YapApp(core: core, store: store, serverUrl: 'http://127.0.0.1:9');
    app.username = 'alice';
    app.phase = Phase.signedIn;
    app.debugSetDevice(alice);
    app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 11)));
    app.debugAddConversation(Conversation(id: convId, peer: 'bob', state: ConversationState.joined));
    return (app: app, alice: alice, bob: bob, convId: convId, gid: gid, store: store);
  }

  group('1. Native off-thread worker Isolate crypto', () {
    test('vaultSealAsync/OpenAsync, blobSealAsync/OpenAsync, and kdfSlowAsync run cleanly off-thread', () async {
      final key = Uint8List.fromList(List.generate(32, (i) => i * 7 & 0xff));
      final plain = Uint8List.fromList(List.generate(4096, (i) => i & 0xff));

      final sealedVault = await core.vaultSealAsync(key, 'ctx:worker', plain);
      expect((backend as native_backend.NativeBackend).isWorkerRunning, isTrue,
          reason: 'callAsync offloads to persistent worker Isolate outside FakeAsync');
      final openedVault = await core.vaultOpenAsync(key, 'ctx:worker', sealedVault);
      expect(openedVault, plain);

      final sealedBlob = await core.blobSealAsync(key, plain);
      final openedBlob = await core.blobOpenAsync(key, sealedBlob);
      expect(openedBlob, plain);

      final salt = Uint8List.fromList(List.generate(16, (i) => i + 1));
      final derivedAsync = await core.kdfSlowAsync(Uint8List.fromList(utf8.encode('123456')), salt);
      final derivedSync = core.kdfSlow(Uint8List.fromList(utf8.encode('123456')), salt);
      expect(derivedAsync, derivedSync);

      // OPAQUE start calls work over the same persistent worker isolate
      final reg = await core.authRegisterStartAsync('correct horse battery staple');
      expect(reg.request, isNotEmpty);
      final login = await core.authLoginStartAsync('correct horse battery staple');
      expect(login.request, isNotEmpty);
    });
  });

  group('2. Storage durability, StorageTransientException & TabLock coordination', () {
    test('StorageTransientException during boot recovers cleanly without wiping local device blob', () async {
      final store = _TrackingStore();
      await store.putString('last_user', 'alice');
      await store.putSecret('session.alice', 'tok-123');
      final localKey = await store.secretKey('local.alice');
      final dev = core.deviceNew('alice/d1');
      final devBlob = core.deviceExport(dev, localKey);
      core.deviceFree(dev);
      await store.putBytes('device.alice', devBlob);
      await store.putString('deviceid.alice', 'dev-1');
      store.throwTransientOnDeviceGet = true;

      final app = YapApp(core: core, store: store, serverUrl: 'http://127.0.0.1:9');
      app.api = ApiClient(
        'http://127.0.0.1:9',
        client: MockClient((req) async {
          if (req.url.path == '/api/v1/me') {
            return http.Response(jsonEncode({'username': 'alice'}), 200);
          }
          return http.Response('{}', 404);
        }),
      );
      final errors = <Object>[];
      app.onBackgroundError = (e, _) => errors.add(e);
      addTearDown(app.dispose);

      await app.boot();

      expect(app.phase, Phase.signedOut);
      expect(errors.any((e) => e is StorageTransientException), isTrue);
      // Local device blob must NOT have been wiped!
      store.throwTransientOnDeviceGet = false;
      expect(await store.getBytes('device.alice'), devBlob);
      expect(await store.getString('deviceid.alice'), 'dev-1');
    });

    test('multi-tab conflict pauses sync and takeOverSession() acquires lock and resumes', () async {
      final store = _TrackingStore();
      await store.putString('last_user', 'alice');
      await store.putSecret('session.alice', 'tok-123');
      final localKey = await store.secretKey('local.alice');
      await store.putSecret('hist.alice', base64.encode(randomBytes(32)));
      final dev = core.deviceNew('alice/d1');
      await store.putBytes('device.alice', core.deviceExport(dev, localKey));
      core.deviceFree(dev);
      await store.putString('deviceid.alice', 'dev-1');

      final tabLock = _FakeTabLock(allowAcquire: false);
      var attachCalls = 0;
      final app = YapApp(core: core, store: store, serverUrl: 'http://127.0.0.1:9', tabLock: tabLock);
      app.api = ApiClient(
        'http://127.0.0.1:9',
        client: MockClient((req) async {
          if (req.url.path == '/api/v1/me') {
            return http.Response(jsonEncode({'username': 'alice'}), 200);
          }
          if (req.url.path == '/api/v1/devices/attach') {
            attachCalls++;
            return http.Response(jsonEncode({'status': 'approved'}), 200);
          }
          if (req.url.path == '/api/v1/devices/me/key-packages/count') {
            return http.Response(jsonEncode({'count': 20}), 200);
          }
          if (req.url.path == '/api/v1/devices/pending') {
            return http.Response(jsonEncode({'pending': []}), 200);
          }
          if (req.url.path == '/api/v1/welcomes') {
            return http.Response(jsonEncode({'welcomes': []}), 200);
          }
          if (req.url.path == '/api/v1/conversations') {
            return http.Response(jsonEncode({'conversations': []}), 200);
          }
          if (req.url.path == '/api/v1/blocks') {
            return http.Response(jsonEncode({'blocked': []}), 200);
          }
          if (req.url.path == '/api/v1/account/settings') {
            return http.Response(jsonEncode({'version': 0, 'data': null}), 200);
          }
          return http.Response('{}', 404);
        }),
      );
      addTearDown(app.dispose);

      await app.boot();
      expect(app.multiTabConflict, isTrue);
      expect(attachCalls, 0, reason: 'conflicted tab must not mutate device/MLS state before takeover');

      await app.takeOverSession();
      expect(app.multiTabConflict, isFalse);
      expect(tabLock.takeOverCalls, 1);
      expect(attachCalls, 1);

      // If another tab takes over later, this tab detects lock loss cleanly
      tabLock.simulateLostToOtherTab();
      expect(app.multiTabConflict, isTrue);
    });
  });

  group('3. MLS reliability & eliminating decrypt failures', () {
    test('CoreException.isOwnCommit recognizes own commit errors', () {
      expect(CoreException('own commit').isOwnCommit, isTrue);
      expect(CoreException('own message').isOwnCommit, isFalse);
    });

    test('_send passes base_seq and retries on 409 after fetching missing commit into new epoch', () async {
      final h = makePair();
      final carol = core.deviceNew('carol/c1');
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
        core.deviceFree(carol);
      });
      final c = h.app.conversation(h.convId)!;

      // Bob commits a member addition (advancing the group epoch on the server to seq 1).
      final bobAdd = core.convAddMembers(h.bob, h.gid, [core.keyPackage(carol)]);
      core.convJoin(carol, bobAdd.welcome);

      final seenBaseSeqs = <int?>[];
      final postedCiphertexts = <Uint8List>[];
      var postAttempt = 0;
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.method == 'POST' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            seenBaseSeqs.add(body['base_seq'] as int?);
            postAttempt++;
            if (postAttempt == 1) {
              return http.Response(jsonEncode({'error': 'conversation changed'}), 409);
            }
            postedCiphertexts.add(b64d(body['data'] as String));
            return http.Response(jsonEncode({'seq': 2}), 200);
          }
          if (req.method == 'GET' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            final after = int.parse(req.url.queryParameters['after'] ?? '0');
            if (after == 0) {
              return http.Response(
                jsonEncode({
                  'messages': [
                    {'seq': 1, 'kind': 2, 'data': b64e(bobAdd.commit)},
                  ],
                }),
                200,
              );
            }
            return http.Response(jsonEncode({'messages': []}), 200);
          }
          return http.Response('{}', 200);
        }),
      );

      await h.app.sendMessage(c, 'after epoch bump');

      expect(seenBaseSeqs, [0, 1], reason: 'first attempt sent base_seq 0, retry sent updated base_seq 1');
      expect(postedCiphertexts, hasLength(1));
      // Carol (who joined at the new epoch) MUST be able to decrypt Alice's retried message!
      final decryptedByCarol = core.convDecrypt(carol, h.gid, postedCiphertexts.single);
      final payload = jsonDecode(utf8.decode(decryptedByCarol.plaintext)) as Map<String, dynamic>;
      expect(payload['body'], 'after epoch bump');
      expect(c.lastSeq, 2);
    });

    test('staged commit survives network timeout via pendingCommitHash and confirms on _fetchMissing', () async {
      final h = makePair();
      final carol = core.deviceNew('carol/c1');
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
        core.deviceFree(carol);
      });
      final c = h.app.conversation(h.convId)!
        ..kind = 'group'
        ..creator = 'alice'
        ..members = [
          GroupMember(username: 'alice', state: 'joined'),
          GroupMember(username: 'bob', state: 'joined'),
        ];
      final carolKp = core.keyPackage(carol);
      Uint8List? serverAcceptedCommit;
      var logReturned = false;

      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.method == 'POST' && req.url.path == '/api/v1/users/carol/key-packages') {
            return http.Response(
              jsonEncode({
                'devices': [
                  {'device_id': 'carol-dev', 'key_package': b64e(carolKp)},
                ],
              }),
              200,
            );
          }
          if (req.method == 'GET' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            if (serverAcceptedCommit != null && !logReturned) {
              logReturned = true;
              return http.Response(
                jsonEncode({
                  'messages': [
                    {'seq': 1, 'kind': 2, 'data': b64e(serverAcceptedCommit!)},
                  ],
                }),
                200,
              );
            }
            return http.Response(jsonEncode({'messages': []}), 200);
          }
          if (req.method == 'POST' && req.url.path == '/api/v1/conversations/${h.convId}/members') {
            // Server actually persisted the commit, then connection timed out before reply!
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            serverAcceptedCommit = b64d(body['commit'] as String);
            throw http.ClientException('connection timed out');
          }
          return http.Response('{}', 200);
        }),
      );

      final epochBefore = core.convEpoch(h.alice, h.gid);
      await expectLater(() => h.app.addMember(c, 'carol'), throwsA(isA<ApiException>()));

      // Pending commit hash MUST still be preserved (NOT discarded on status == 0 timeout!)
      expect(c.pendingCommitHash, isNotNull);
      expect(core.convEpoch(h.alice, h.gid), epochBefore, reason: 'still staged awaiting confirmation');

      // When server log delivers our own commit (seq 1, kind 2), _applyEntryCore matches
      // pendingCommitHash and confirms the staged commit into the new epoch!
      await h.app.debugApplyLogEntry(h.convId, 1, serverAcceptedCommit!);
      // Wait: debugApplyLogEntry uses kind 1; send a real kind-2 commit through _fetchMissing via 409 or direct refresh!
      // Reset logReturned and run through a real refresh or send that fetches the kind-2 entry:
      c.lastSeq = 0;
      c.clearDecryptFailure(1);
      c.removeMessagesWhere((m) => m.seq == 1);
      logReturned = false;
      h.app.debugSetHistoryKey(randomBytes(32));
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.method == 'GET' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            final after = int.parse(req.url.queryParameters['after'] ?? '0');
            if (after == 0) {
              return http.Response(
                jsonEncode({
                  'messages': [
                    {'seq': 1, 'kind': 2, 'data': b64e(serverAcceptedCommit!)},
                  ],
                }),
                200,
              );
            }
            return http.Response(jsonEncode({'messages': []}), 200);
          }
          if (req.method == 'POST' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            if ((body['base_seq'] as int) < 1) {
              return http.Response(jsonEncode({'error': 'conversation changed'}), 409);
            }
            return http.Response(jsonEncode({'seq': 2}), 200);
          }
          return http.Response('{}', 200);
        }),
      );

      await h.app.sendMessage(c, 'hello carol');
      expect(c.pendingCommitHash, isNull, reason: 'confirmed and cleared on matching commit');
      expect(core.convEpoch(h.alice, h.gid), epochBefore + 1);
    });

    test('decrypt failure records diagnostics, decryptFailedSeqs (capped at 30), and heals from archive', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
      });
      final histKey = randomBytes(32);
      h.app.debugSetHistoryKey(histKey);
      final c = h.app.conversation(h.convId)!;

      // Seal the real archive copy for seq 1
      final archivedMsg = ChatMessage(
        seq: 1,
        mine: false,
        time: DateTime.utc(2026, 12, 26, 12, 0),
        text: 'healed from archive!',
        sender: 'bob',
      );
      final sealedArchive = core.vaultSeal(
        histKey,
        'arch:${h.convId}:1',
        Uint8List.fromList(utf8.encode(jsonEncode(YapAppArchive.archiveRow(archivedMsg)))),
      );

      var archiveQueries = 0;
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.method == 'GET' && req.url.path == '/api/v1/archive/${h.convId}') {
            archiveQueries++;
            return http.Response(
              jsonEncode({
                'entries': [
                  {'seq': 1, 'data': b64e(sealedArchive)},
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        }),
      );

      diagnostics.clear();
      final bgErrors = <Object>[];
      h.app.onBackgroundError = (e, _) => bgErrors.add(e);

      // Feed garbage ciphertext -> MLS decrypt fails
      await h.app.debugApplyLogEntry(h.convId, 1, Uint8List.fromList([1, 2, 3, 4, 5]));
      expect(bgErrors, isNotEmpty);
      expect(diagnostics.events.any((e) => e.area == 'mls' && e.code == 'decrypt.failed'), isTrue);

      // Explicit heal (in case unawaited heal is still scheduling) ensures placeholder is replaced
      await h.app.debugHealDecryptFailures(h.convId);
      expect(archiveQueries, greaterThanOrEqualTo(1));
      expect(c.messageAt(1)?.text, 'healed from archive!');
      expect(c.decryptFailedSeqs, isEmpty);

      // Verify decryptFailedSeqs cap at 30 entries and metaJson persistence
      for (var i = 1; i <= 45; i++) {
        c.recordDecryptFailure(i);
      }
      expect(c.decryptFailedSeqs.length, 30);
      expect(c.decryptFailedSeqs.contains(1), isFalse);
      expect(c.decryptFailedSeqs.contains(45), isTrue);
      final restored = Conversation.fromMeta(jsonDecode(jsonEncode(c.metaJson())) as Map<String, dynamic>);
      expect(restored.decryptFailedSeqs, c.decryptFailedSeqs);
    });

    test('_handleWelcome re-joins an existing non-stale conversation when joinSeq > lastSeq', () async {
      final convId = newUuid();
      final gid = uuidBytes(convId);
      final alice = core.deviceNew('alice/a1');
      final bob1 = core.deviceNew('bob/b1');
      final bob2 = core.deviceNew('bob/b2');
      core.convCreate(alice, gid);
      final added1 = core.convAddMembers(alice, gid, [core.keyPackage(bob1)]);
      core.convJoin(bob1, added1.welcome);
      final added2 = core.convAddMembers(alice, gid, [core.keyPackage(bob2)]);

      final store = _TrackingStore();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      app.username = 'bob';
      app.phase = Phase.signedIn;
      app.debugSetDevice(bob2);
      app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 3)));
      // Existing non-stale conversation with older lastSeq (2), while Welcome is at joinSeq 5
      app.debugAddConversation(
        Conversation(id: convId, peer: 'alice', state: ConversationState.joined, lastSeq: 2, archiveUntil: 1),
      );
      app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.url.path == '/api/v1/conversations') {
            return http.Response(
              jsonEncode({
                'conversations': [
                  {
                    'id': convId,
                    'state': 'joined',
                    'last_seq': 5,
                    'kind': 'dm',
                    'members': [
                      {'username': 'alice', 'state': 'joined'},
                      {'username': 'bob', 'state': 'joined'},
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.method == 'DELETE' && req.url.path.startsWith('/api/v1/welcomes/')) {
            return http.Response('', 204);
          }
          return http.Response('{}', 200);
        }),
      );
      addTearDown(() {
        app.dispose();
        core.deviceFree(alice);
        core.deviceFree(bob1);
      });

      await app.debugHandleWelcome(99, convId, added2.welcome, 5);

      final c = app.conversation(convId)!;
      expect(c.lastSeq, 5);
      expect(c.archiveUntil, 5);
      expect(c.stale, isFalse);
      // bob2 joined the MLS group and can now decrypt Alice's next message!
      final ct = core.convEncrypt(alice, gid, Uint8List.fromList(utf8.encode(jsonEncode({'ts': 1800000000000, 'body': 'welcome back'}))));
      await app.debugApplyLogEntry(convId, 6, ct);
      expect(c.messageAt(6)?.text, 'welcome back');
    });

    test('atomic putBytesBatch commits device + msgs + convs together on receive', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
      });
      h.store.batches.clear();
      final ct = core.convEncrypt(
        h.bob,
        h.gid,
        Uint8List.fromList(utf8.encode(jsonEncode({'ts': 1800000000000, 'body': 'atomic'}))),
      );
      await h.app.debugApplyLogEntry(h.convId, 1, ct);

      expect(h.store.batches, hasLength(1));
      final batch = h.store.batches.single;
      expect(batch.keys, containsAll(['device.alice', 'msgs.alice.${h.convId}.p0', 'convs.alice']));
    });
  });

  group('4. 0ms Optimistic Instant Text Send', () {
    test('inserts pending message synchronously at 0ms, delivers FIFO, handles failure/retry/discard/cancel', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
      });
      final c = h.app.conversation(h.convId)!;

      // Synchronous pre-flight validation
      expect(() => h.app.sendMessageOptimistic(c, '   '), throwsA(isA<MessageActionException>()));
      expect(() => h.app.sendMessageOptimistic(c, 'a' * (maxMessageChars + 1)), throwsA(isA<MessageActionException>()));
      expect(() => h.app.sendMessageOptimistic(c, 'hi', replyToSeq: 0), throwsA(isA<ArgumentError>()));

      var nextSeq = 1;
      final gates = <Completer<void>>[];
      final sentTexts = <String>[];
      var failNext = false;
      final retractedSeqs = <int>[];

      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.method == 'POST' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            final ct = b64d(body['data'] as String);
            final dec = core.convDecrypt(h.bob, h.gid, ct);
            final payload = jsonDecode(utf8.decode(dec.plaintext)) as Map<String, dynamic>;
            if (payload['ctl'] == 'retract') {
              retractedSeqs.add((payload['cd'] as Map)['t'] as int);
              return http.Response(jsonEncode({'seq': nextSeq++}), 200);
            }
            if (gates.isNotEmpty) {
              final g = gates.removeAt(0);
              await g.future;
            }
            if (failNext) {
              failNext = false;
              return http.Response(jsonEncode({'error': 'server error'}), 500);
            }
            sentTexts.add(payload['body'] as String);
            return http.Response(jsonEncode({'seq': nextSeq++}), 200);
          }
          return http.Response('', 204);
        }),
      );

      var msgNotifies = 0;
      h.app.messagesChanges(h.convId).addListener(() => msgNotifies++);

      final g1 = Completer<void>();
      final g2 = Completer<void>();
      gates.addAll([g1, g2]);

      // Send two messages rapidly — both appear synchronously at 0ms!
      final r1 = h.app.sendMessageOptimistic(c, 'first');
      final r2 = h.app.sendMessageOptimistic(c, 'second');

      expect(c.pendingMessages.map((m) => m.text).toList(), ['first', 'second']);
      expect(r1.pending.sendStatus, MessageSendStatus.sending);
      expect(r1.pending.localId, isNotNull);
      expect(lastVisibleMessage(c)?.text, 'second', reason: 'chat list preview reflects optimistic send at 0ms');
      expect(msgNotifies, greaterThanOrEqualTo(2));

      g1.complete();
      final m1 = await r1.done;
      expect(m1, isNotNull);
      expect(m1!.localId, r1.pending.localId);
      expect(m1.sendStatus, MessageSendStatus.sent);
      expect(c.pendingMessages.map((m) => m.text).toList(), ['second']);

      g2.complete();
      final m2 = await r2.done;
      expect(m2, isNotNull);
      expect(sentTexts, ['first', 'second'], reason: 'FIFO delivery order preserved');
      expect(c.pendingMessages, isEmpty);

      // Failure -> retry -> success
      failNext = true;
      final rFail = h.app.sendMessageOptimistic(c, 'flaky');
      final failedRes = await rFail.done;
      expect(failedRes, isNull);
      expect(rFail.pending.sendStatus, MessageSendStatus.failed);
      expect(rFail.pending.sendError, 'server error');
      expect(c.pendingMessages, contains(rFail.pending));

      await h.app.retryPendingMessage(h.convId, rFail.pending.localId!);
      expect(c.pendingMessages, isEmpty);
      expect(sentTexts.last, 'flaky');

      // Failure -> discard
      failNext = true;
      final rDiscard = h.app.sendMessageOptimistic(c, 'throwaway');
      await rDiscard.done;
      expect(rDiscard.pending.sendStatus, MessageSendStatus.failed);
      h.app.discardPendingMessage(h.convId, rDiscard.pending.localId!);
      expect(c.pendingMessages, isEmpty);

      // Cancel while in flight -> auto-retracts once server assigns seq
      final gCancel = Completer<void>();
      gates.add(gCancel);
      final rCancel = h.app.sendMessageOptimistic(c, 'oops cancel me');
      // Wait a microtask so _dispatchOptimistic enters _send and pauses on gCancel
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await h.app.cancelPendingOrUndo(h.convId, localId: rCancel.pending.localId);
      gCancel.complete();
      final cancelledMsg = await rCancel.done;
      expect(cancelledMsg, isNotNull);
      expect(retractedSeqs, contains(cancelledMsg!.seq));
      expect(c.messageAt(cancelledMsg.seq)?.retracted, isTrue);

      await h.app.flushPendingSaves();
    });
  });

  group('5. Performance, sharding, attachment queue & GIF ANIMEXTS1.0', () {
    test('Conversation O(1) messageAt, latestOwnSeq, and earliestExpiry stay consistent', () {
      final t0 = DateTime.utc(2026, 12, 26, 10, 0);
      final c = Conversation(id: 'c1', peer: 'bob', state: ConversationState.joined);
      c.addMessage(ChatMessage(seq: 1, mine: false, time: t0, text: 'a', sender: 'bob', ex: 120));
      c.addMessage(ChatMessage(seq: 2, mine: true, time: t0, text: 'b', sender: 'alice', ex: 60));
      c.addMessage(ChatMessage(seq: 3, mine: true, time: t0, text: 'c', sender: 'alice'));

      expect(c.messageAt(2)?.text, 'b');
      expect(c.latestOwnSeq, 3);
      expect(isLatestOwnMessage(c, c.messageAt(3)!), isTrue);
      expect(isLatestOwnMessage(c, c.messageAt(2)!), isFalse);
      expect(c.earliestExpiry, t0.add(const Duration(seconds: 60)));

      // Removing seq 2 advances earliestExpiry to seq 1's expiry
      c.removeMessagesWhere((m) => m.seq == 2);
      expect(c.messageAt(2), isNull);
      expect(c.earliestExpiry, t0.add(const Duration(seconds: 120)));

      // Replacing seq 1 with non-expiring message clears earliestExpiry
      c.replaceMessage(ChatMessage(seq: 1, mine: false, time: t0, text: 'a2', sender: 'bob'));
      expect(c.messageAt(1)?.text, 'a2');
      expect(c.earliestExpiry, isNull);

      // Removing seq 3 resets latestOwnSeq
      c.hideSeq(3);
      expect(c.latestOwnSeq, 0);
    });

    test('sharded 200-message vault pages only rewrite dirty pages and migrate legacy single-blob cleanly', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
      });
      final c = h.app.conversation(h.convId)!;
      final key = Uint8List.fromList(List.generate(32, (i) => i + 11));

      // Seed a legacy single-blob store entry containing 205 messages (pages 0 and 1)
      final legacyMsgs = [
        for (var seq = 1; seq <= 205; seq++)
          ChatMessage(seq: seq, mine: false, time: DateTime.utc(2026, 12, 26, 0, 0, seq), text: 'm$seq', sender: 'bob').toJson(),
      ];
      final sealedLegacy = core.vaultSeal(
        key,
        'msgs:alice:${h.convId}',
        Uint8List.fromList(utf8.encode(jsonEncode(legacyMsgs))),
      );
      await h.store.putBytes('msgs.alice.${h.convId}', sealedLegacy);
      final sealedConvs = core.vaultSeal(
        key,
        'convs:alice',
        Uint8List.fromList(utf8.encode(jsonEncode([c.metaJson()]))),
      );
      await h.store.putBytes('convs.alice', sealedConvs);

      // Reload from legacy single-blob
      await h.app.debugReloadLocal(lazy: false);
      final loaded = h.app.conversation(h.convId)!;
      expect(loaded.messages.length, 205);
      expect(loaded.hasLegacyMessagesBlob, isTrue);

      // First save migrates both pages (p0 & p1) and removes legacy single-blob key
      h.store.writtenKeys.clear();
      h.store.deletedKeys.clear();
      final ct206 = core.convEncrypt(
        h.bob,
        h.gid,
        Uint8List.fromList(utf8.encode(jsonEncode({'ts': 1800000000000, 'body': 'm206'}))),
      );
      await h.app.debugApplyLogEntry(h.convId, 206, ct206);
      expect(h.store.writtenKeys, containsAll(['msgs.alice.${h.convId}.p0', 'msgs.alice.${h.convId}.p1']));
      expect(h.store.deletedKeys, contains('msgs.alice.${h.convId}'));

      // Next message (seq 207, page 1) must ONLY write page 1, NOT page 0!
      h.store.writtenKeys.clear();
      final ct207 = core.convEncrypt(
        h.bob,
        h.gid,
        Uint8List.fromList(utf8.encode(jsonEncode({'ts': 1800000001000, 'body': 'm207'}))),
      );
      await h.app.debugApplyLogEntry(h.convId, 207, ct207);
      expect(h.store.writtenKeys, contains('msgs.alice.${h.convId}.p1'));
      expect(h.store.writtenKeys, isNot(contains('msgs.alice.${h.convId}.p0')));

      // Reload from sharded pages verifies all 207 messages survive intact
      await h.app.debugReloadLocal(lazy: false);
      final reloaded = h.app.conversation(h.convId)!;
      expect(reloaded.messages.length, 207);
      expect(reloaded.messageAt(1)?.text, 'm1');
      expect(reloaded.messageAt(206)?.text, 'm206');
      expect(reloaded.messageAt(207)?.text, 'm207');
    });

    test('loadAttachment enforces bounded concurrency, LIFO priority, isStillNeeded skip, and >8MB non-cache', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
      });

      final blobs = <String, ({Attachment att, Uint8List plain, Uint8List sealed})>{};
      for (var i = 0; i < 10; i++) {
        final key = randomBytes(32);
        final plain = Uint8List.fromList(List.filled(64, i + 1));
        final sealed = core.blobSeal(key, plain);
        final id = 'b$i';
        blobs[id] = (
          att: Attachment(id: id, key: key, name: '$id.bin', mime: 'application/octet-stream', size: plain.length),
          plain: plain,
          sealed: sealed,
        );
      }

      var active = 0;
      var maxObserved = 0;
      final order = <String>[];
      final gates = <String, Completer<void>>{};
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          final id = req.url.path.split('/').last;
          order.add(id);
          active++;
          if (active > maxObserved) maxObserved = active;
          final gate = gates[id];
          if (gate != null) await gate.future;
          active--;
          return http.Response.bytes(blobs[id]!.sealed, 200);
        }),
      );

      // Hold the first 6 slots so remaining requests queue up
      for (var i = 0; i < 6; i++) {
        gates['b$i'] = Completer<void>();
      }

      final futs = <Future<Uint8List>>[];
      for (var i = 0; i < 6; i++) {
        futs.add(h.app.loadAttachment(blobs['b$i']!.att));
      }
      // Queue b6 (will become unneeded before dispatch!), b7, and b8 (newest -> LIFO runs b8 before b7!)
      var needB6 = true;
      final f6 = h.app.loadAttachment(blobs['b6']!.att, isStillNeeded: () => needB6);
      final f6Expect = expectLater(f6, throwsA(isA<AttachmentException>()));
      final f7 = h.app.loadAttachment(blobs['b7']!.att);
      final f8 = h.app.loadAttachment(blobs['b8']!.att);

      // Scroll past b6 while it is still queued
      needB6 = false;

      // Release all gates
      for (final g in gates.values) {
        g.complete();
      }
      await Future.wait(futs);
      await f6Expect;
      expect(await f7, blobs['b7']!.plain);
      expect(await f8, blobs['b8']!.plain);

      expect(maxObserved, lessThanOrEqualTo(6));
      expect(order, isNot(contains('b6')), reason: 'scrolled-past item skipped before hitting network');
      expect(order.indexOf('b8'), lessThan(order.indexOf('b7')), reason: 'LIFO runs latest requested first');
      expect(h.app.cachedAttachmentBytes('b8'), blobs['b8']!.plain);

      // Single blob > 8 MB must NOT be stored in memory cache
      final bigKey = randomBytes(32);
      final bigPlain = Uint8List(8 * 1024 * 1024 + 16);
      final bigSealed = core.blobSeal(bigKey, bigPlain);
      final bigAtt = Attachment(id: 'big', key: bigKey, name: 'big.bin', mime: 'application/octet-stream', size: bigPlain.length);
      blobs['big'] = (att: bigAtt, plain: bigPlain, sealed: bigSealed);
      final gotBig = await h.app.loadAttachment(bigAtt);
      expect(gotBig.length, bigPlain.length);
      expect(h.app.cachedAttachmentBytes('big'), isNull);
    });

    test('stripImageMetadata preserves both NETSCAPE2.0 and ANIMEXTS1.0 GIF loop blocks while stripping comments', () {
      Uint8List buildGifWithAppExt(String appId, {required bool withComment}) {
        return Uint8List.fromList([
          ...'GIF89a'.codeUnits,
          1, 0, 1, 0, // 1x1
          0x00, 0, 0, // no GCT
          // Application extension (loop)
          0x21, 0xFF, 11, ...appId.codeUnits,
          3, 1, 0, 0, 0, // sub-block (loop forever) + terminator
          if (withComment) ...[
            0x21, 0xFE, 6, ...'secret'.codeUnits, 0, // comment block
          ],
          // Other non-loop app extension to be stripped
          0x21, 0xFF, 11, ...'XMP DataXMP'.codeUnits,
          3, 1, 2, 3, 0,
          // Trailer
          0x3B,
        ]);
      }

      for (final appId in ['NETSCAPE2.0', 'ANIMEXTS1.0']) {
        final input = buildGifWithAppExt(appId, withComment: true);
        final out = stripImageMetadata(input);
        final asLatin1 = String.fromCharCodes(out);
        expect(asLatin1.contains(appId), isTrue, reason: '$appId loop extension must be preserved');
        expect(asLatin1.contains('secret'), isFalse, reason: 'GIF comment must be stripped');
        expect(asLatin1.contains('XMP DataXMP'), isFalse, reason: 'non-loop app extension must be stripped');
      }
    });
  });

  group('6. Adversarial review defect regressions', () {
    test('#1: mismatched Welcome in _handleWelcome leaves existing active MLS group untouched', () async {
      final h = makePair();
      final mallory = core.deviceNew('mallory/m1');
      final decoy = core.deviceNew('decoy/d1');
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
        core.deviceFree(mallory);
        core.deviceFree(decoy);
      });

      // Mallory builds a higher-epoch group with Alice's real group_id and invites Alice,
      // delivered under a different conversation id `otherConvId`.
      final otherConvId = newUuid();
      core.convCreate(mallory, h.gid);
      core.convAddMembers(mallory, h.gid, [core.keyPackage(decoy)]);
      final evilAdd = core.convAddMembers(mallory, h.gid, [core.keyPackage(h.alice)]);

      final errors = <Object>[];
      h.app.onBackgroundError = (e, _) => errors.add(e);
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.url.path == '/api/v1/conversations') {
            return http.Response(jsonEncode({'conversations': []}), 200);
          }
          return http.Response('', 204);
        }),
      );

      final epochBefore = core.convEpoch(h.alice, h.gid);
      await h.app.debugHandleWelcome(77, otherConvId, evilAdd.welcome, 1);

      expect(errors, isNotEmpty);
      expect(h.app.conversation(otherConvId), isNull);
      expect(core.convEpoch(h.alice, h.gid), epochBefore);
      // Real conversation with Bob still decrypts cleanly!
      final realCt = core.convEncrypt(
        h.bob,
        h.gid,
        Uint8List.fromList(utf8.encode(jsonEncode({'ts': 1800000000000, 'body': 'still safe'}))),
      );
      await h.app.debugApplyLogEntry(h.convId, 1, realCt);
      expect(h.app.conversation(h.convId)!.messageAt(1)?.text, 'still safe');
    });

    test('#2: mismatched OwnCommit does not confirm staged commit, and peer commit clears pendingCommitHash', () async {
      final h = makePair();
      final carol = core.deviceNew('carol/c1');
      final dave = core.deviceNew('dave/d1');
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
        core.deviceFree(carol);
        core.deviceFree(dave);
      });
      final c = h.app.conversation(h.convId)!;

      // Alice creates two different commits from the same epoch:
      // 1) An old own commit (discarded locally)
      final staleOwn = core.convAddMembersStaged(h.alice, h.gid, [core.keyPackage(carol)]);
      core.convCommitDiscard(h.alice, h.gid);
      // 2) A NEW staged commit whose hash is stored in c.pendingCommitHash
      final currentStaged = core.convAddMembersStaged(h.alice, h.gid, [core.keyPackage(dave)]);
      final expectedPendingHash = base64.encode(core.deriveKey(currentStaged.commit, 'pending-commit'));
      c.pendingCommitHash = expectedPendingHash;
      final epochBefore = core.convEpoch(h.alice, h.gid);

      // Server log feeds the DIFFERENT own commit (`staleOwn.commit`), which returns OwnCommit
      // from convApplyCommit but does NOT match pendingCommitHash.
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.method == 'GET' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            final after = int.parse(req.url.queryParameters['after'] ?? '0');
            if (after == 0) {
              return http.Response(
                jsonEncode({
                  'messages': [
                    {'seq': 1, 'kind': 2, 'data': b64e(staleOwn.commit)},
                  ],
                }),
                200,
              );
            }
            return http.Response(jsonEncode({'messages': []}), 200);
          }
          if (req.method == 'POST' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            return http.Response(jsonEncode({'error': 'conflict'}), 409);
          }
          return http.Response('{}', 200);
        }),
      );

      // Trigger _fetchMissing via 409 path; it must NOT confirm our unrelated staged commit!
      await expectLater(() => h.app.sendMessage(c, 'probe'), throwsA(isA<ApiException>()));
      expect(core.convEpoch(h.alice, h.gid), epochBefore,
          reason: 'mismatched OwnCommit must NOT confirm an unrelated staged commit');
      expect(c.pendingCommitHash, expectedPendingHash);

      // Now Bob commits a peer commit from epochBefore -> Alice applies it and clears pendingCommitHash!
      final bobCommit = core.convAddMembers(h.bob, h.gid, [core.keyPackage(carol)]).commit;
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.method == 'GET' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            final after = int.parse(req.url.queryParameters['after'] ?? '0');
            if (after < 2) {
              return http.Response(
                jsonEncode({
                  'messages': [
                    {'seq': 2, 'kind': 2, 'data': b64e(bobCommit)},
                  ],
                }),
                200,
              );
            }
            return http.Response(jsonEncode({'messages': []}), 200);
          }
          if (req.method == 'POST' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            if ((body['base_seq'] as int) < 2) {
              return http.Response(jsonEncode({'error': 'conflict'}), 409);
            }
            return http.Response(jsonEncode({'seq': 3}), 200);
          }
          return http.Response('{}', 200);
        }),
      );

      await h.app.sendMessage(c, 'after peer commit');
      expect(c.pendingCommitHash, isNull, reason: 'peer commit must clear stale pendingCommitHash');
      expect(core.convEpoch(h.alice, h.gid), epochBefore + 1);
    });

    test('#3a: sending is blocked when multiTabConflict is true', () async {
      final store = _TrackingStore();
      await store.putString('last_user', 'alice');
      await store.putSecret('session.alice', 'tok-123');
      final localKey = await store.secretKey('local.alice');
      await store.putSecret('hist.alice', base64.encode(randomBytes(32)));
      final dev = core.deviceNew('alice/d1');
      final convId = newUuid();
      final gid = uuidBytes(convId);
      core.convCreate(dev, gid);
      await store.putBytes('device.alice', core.deviceExport(dev, localKey));
      core.deviceFree(dev);
      await store.putString('deviceid.alice', 'dev-1');

      final tabLock = _FakeTabLock(allowAcquire: false);
      final app = YapApp(core: core, store: store, serverUrl: 'http://127.0.0.1:9', tabLock: tabLock);
      app.api = ApiClient(
        'http://127.0.0.1:9',
        client: MockClient((req) async {
          if (req.url.path == '/api/v1/me') {
            return http.Response(jsonEncode({'username': 'alice'}), 200);
          }
          return http.Response('{}', 404);
        }),
      );
      addTearDown(app.dispose);

      await app.boot();
      expect(app.multiTabConflict, isTrue);

      final c = Conversation(id: convId, peer: 'bob', state: ConversationState.joined);
      app.debugAddConversation(c);

      await expectLater(
        () => app.sendMessage(c, 'blocked'),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('Use here'))),
      );
      expect(
        () => app.sendMessageOptimistic(c, 'blocked optimistic'),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('Use here'))),
      );
      expect(c.pendingMessages, isEmpty);
    });

    test('#4: clearAllLocalHistory and _enforceDeleted wipe unloaded sharded chats and _saveMessages commits convs atomically', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
      });
      final key = Uint8List.fromList(List.generate(32, (i) => i + 11));

      // Seed 2 conversations with 2 sharded pages each, and reload lazily with 9+ chats or mark unloaded!
      final c1 = h.app.conversation(h.convId)!;
      c1.lastSeq = 205;
      c1.messagePages.addAll({0, 1});
      final page0 = [
        ChatMessage(seq: 1, mine: false, time: DateTime.utc(2026, 12, 26, 0, 0, 1), text: 'p0', sender: 'bob').toJson(),
      ];
      final page1 = [
        ChatMessage(seq: 205, mine: false, time: DateTime.utc(2026, 12, 26, 0, 3, 25), text: 'p1', sender: 'bob').toJson(),
      ];
      await h.store.putBytes(
        'msgs.alice.${c1.id}.p0',
        core.vaultSeal(key, 'msgs:alice:${c1.id}:p0', Uint8List.fromList(utf8.encode(jsonEncode(page0)))),
      );
      await h.store.putBytes(
        'msgs.alice.${c1.id}.p1',
        core.vaultSeal(key, 'msgs:alice:${c1.id}:p1', Uint8List.fromList(utf8.encode(jsonEncode(page1)))),
      );
      await h.store.putBytes(
        'convs.alice',
        core.vaultSeal(key, 'convs:alice', Uint8List.fromList(utf8.encode(jsonEncode([c1.metaJson()])))),
      );

      // Force unloaded state (as happens with lazy hydration for chats beyond _eagerHydrateLimit)
      c1.clearMessages();
      c1.messagesLoaded = false;
      expect(c1.messages, isEmpty);
      expect(c1.messagePages, {0, 1});

      // clearAllLocalHistory must wipe all shards and never resurrect them on reload!
      await h.app.clearAllLocalHistory();
      expect(c1.messagesLoaded, isTrue);
      expect(c1.messagePages, isEmpty);
      expect(await h.store.getBytes('msgs.alice.${c1.id}.p0'), isNull);
      expect(await h.store.getBytes('msgs.alice.${c1.id}.p1'), isNull);

      await h.app.debugReloadLocal(lazy: false);
      final reloaded = h.app.conversation(c1.id)!;
      expect(reloaded.messages, isEmpty);
      expect(reloaded.messagePages, isEmpty);

      // Also verify _enforceDeleted wipes unloaded sharded chat when deletedUpTo >= lastSeq
      reloaded.lastSeq = 205;
      reloaded.messagePages.addAll({0, 1});
      reloaded.messagesLoaded = false;
      await h.store.putBytes(
        'msgs.alice.${reloaded.id}.p0',
        core.vaultSeal(key, 'msgs:alice:${reloaded.id}:p0', Uint8List.fromList(utf8.encode(jsonEncode(page0)))),
      );
      await h.store.putBytes(
        'msgs.alice.${reloaded.id}.p1',
        core.vaultSeal(key, 'msgs:alice:${reloaded.id}:p1', Uint8List.fromList(utf8.encode(jsonEncode(page1)))),
      );
      final remoteSettings = h.app.settings.copy()
        ..version = h.app.settings.version + 1
        ..chatPrefs[reloaded.id] = const ChatPref(deletedUpTo: 205);
      await h.app.debugApplyRemoteSettings(remoteSettings);
      expect(reloaded.messagesLoaded, isTrue);
      expect(reloaded.messagePages, isEmpty);
      expect(await h.store.getBytes('msgs.alice.${reloaded.id}.p0'), isNull);
      expect(await h.store.getBytes('msgs.alice.${reloaded.id}.p1'), isNull);

      // Verify _saveMessages writes convs.alice in the same putBytesBatch BEFORE deleting legacy key
      final legacyConv = h.app.conversation(h.convId)!;
      await h.store.putBytes(
        'msgs.alice.${legacyConv.id}',
        core.vaultSeal(key, 'msgs:alice:${legacyConv.id}', Uint8List.fromList(utf8.encode(jsonEncode(page0)))),
      );
      await h.store.putBytes(
        'convs.alice',
        core.vaultSeal(key, 'convs:alice', Uint8List.fromList(utf8.encode(jsonEncode([legacyConv.metaJson()])))),
      );
      await h.app.debugReloadLocal(lazy: false);
      final migrated = h.app.conversation(h.convId)!;
      expect(migrated.hasLegacyMessagesBlob, isTrue);
      h.store.batches.clear();
      h.store.deletedKeys.clear();
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async => http.Response(jsonEncode({'seq': 206}), 200)),
      );
      await h.app.sendMessage(migrated, 'trigger migration');
      expect(
        h.store.batches.any((b) =>
            b.containsKey('convs.alice') && b.containsKey('msgs.alice.${migrated.id}.p0')),
        isTrue,
        reason: '_saveMessages must persist convs.alice atomically with migrated shards before deleting legacy blob',
      );
      expect(h.store.deletedKeys, contains('msgs.alice.${migrated.id}'));
    });

    test('#5a: receiptOf and groupReceiptsFor ignore negative pending seq and unsent statuses', () {
      final dm = Conversation(id: 'c1', peer: 'bob', state: ConversationState.joined);
      dm.receipts['bob'] = (delivered: 10, read: 10);

      final pendingMsg = ChatMessage(
        seq: -1,
        localId: 'loc-1',
        mine: true,
        time: DateTime.utc(2026, 12, 26),
        text: 'sending',
        sender: 'alice',
        sendStatus: MessageSendStatus.sending,
      );
      final failedMsg = ChatMessage(
        seq: -2,
        localId: 'loc-2',
        mine: true,
        time: DateTime.utc(2026, 12, 26),
        text: 'failed',
        sender: 'alice',
        sendStatus: MessageSendStatus.failed,
      );
      final confirmedMsg = ChatMessage(
        seq: 5,
        mine: true,
        time: DateTime.utc(2026, 12, 26),
        text: 'confirmed',
        sender: 'alice',
      );

      expect(receiptOf(dm, pendingMsg), MessageReceipt.sent);
      expect(receiptOf(dm, failedMsg), MessageReceipt.sent);
      expect(receiptOf(dm, confirmedMsg), MessageReceipt.read);

      final group = Conversation(
        id: 'g1',
        peer: 'bob, carol',
        state: ConversationState.joined,
        kind: 'group',
        members: [
          GroupMember(username: 'alice', state: 'joined'),
          GroupMember(username: 'bob', state: 'joined'),
          GroupMember(username: 'carol', state: 'joined'),
        ],
      );
      group.receipts['bob'] = (delivered: 10, read: 10);
      group.receipts['carol'] = (delivered: 10, read: 0);

      final pendingGrp = groupReceiptsFor(group, pendingMsg);
      expect(pendingGrp.read, isEmpty);
      expect(pendingGrp.delivered, isEmpty);
      expect(pendingGrp.pending, ['bob', 'carol']);

      final confirmedGrp = groupReceiptsFor(group, confirmedMsg);
      expect(confirmedGrp.read, ['bob']);
      expect(confirmedGrp.delivered, ['carol']);
      expect(confirmedGrp.pending, isEmpty);
    });

    test('#6b: cancelPendingOrUndo immediately removes queued sending bubble from pendingMessages', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob);
      });
      final c = h.app.conversation(h.convId)!;

      final gate1 = Completer<void>();
      final postedBodies = <String>[];
      var seq = 1;
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.method == 'POST' && req.url.path == '/api/v1/conversations/${h.convId}/messages') {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            final dec = core.convDecrypt(h.bob, h.gid, b64d(body['data'] as String));
            final payload = jsonDecode(utf8.decode(dec.plaintext)) as Map<String, dynamic>;
            if (postedBodies.isEmpty) {
              await gate1.future;
            }
            postedBodies.add(payload['body'] as String);
            return http.Response(jsonEncode({'seq': seq++}), 200);
          }
          return http.Response('', 204);
        }),
      );

      final r1 = h.app.sendMessageOptimistic(c, 'first in flight');
      final r2 = h.app.sendMessageOptimistic(c, 'second queued');
      expect(c.pendingMessages.map((m) => m.localId), [r1.pending.localId, r2.pending.localId]);

      // Cancelling the queued `sending` bubble removes it immediately before r1 even finishes!
      await h.app.cancelPendingOrUndo(h.convId, localId: r2.pending.localId);
      expect(c.pendingMessages.map((m) => m.localId), [r1.pending.localId]);
      expect(r2.pending.cancelRequested, isTrue);

      gate1.complete();
      expect(await r1.done, isNotNull);
      expect(await r2.done, isNull);
      expect(postedBodies, ['first in flight'], reason: 'cancelled queued bubble must never be sent');
      expect(c.pendingMessages, isEmpty);
      await h.app.flushPendingSaves();
    });

    test('#8: YapCore.dispose() cleanly disposes NativeBackend including mid-spawn', () async {
      final extraBackend = await openBackend();
      final extraCore = YapCore(extraBackend);
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final plain = Uint8List.fromList([1, 2, 3, 4]);

      // Start an async worker call (triggers Isolate.spawn) and dispose immediately mid-spawn!
      final inflight = extraCore.vaultSealAsync(key, 'ctx:dispose-race', plain);
      extraCore.dispose();

      // Must resolve cleanly via sync fallback (not hang for 5s timeout or crash) and leave worker stopped.
      final sealed = await inflight.timeout(const Duration(seconds: 2));
      expect(extraCore.vaultOpen(key, 'ctx:dispose-race', sealed), plain);
      expect((extraBackend as native_backend.NativeBackend).isWorkerRunning, isFalse);
    });
  });
}
