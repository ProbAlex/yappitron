// Tests for E2EE profile avatars: API client, AvatarRef validation, AppSettings highest-version
// conflict merge, encoder validation, set/remove/re-upload lifecycle, MLS ctl:'avatar' sender
// binding & version ordering, disk vault hit, blocked-user eviction/refusal, LRU memory cap,
// and eligible-chat broadcast gating.

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/avatar_encoder.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings.dart';

/// Valid 4x4 opaque PNG fixture.
final Uint8List _validPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAFElEQVR4nGP4z8DAAMb//0MZBDkA+EkT7YP5CsUAAAAASUVORK5CYII=',
);

Uint8List _key(int seed) => Uint8List.fromList(List.generate(32, (i) => (i + seed) & 0xFF));

class _AvatarFakeApi implements ApiClient {
  int nextAvatarVersion = 0;
  int putAvatarCalls = 0;
  int deleteAvatarCalls = 0;
  int nextSettingsVersion = 0;
  int nextMsgSeq = 0;
  bool failBlock = false;
  Future<void> Function()? beforePutAvatarReturns;

  final Map<String, ({int version, Uint8List bytes})> serverAvatars = {};
  final List<String> downloadRequests = [];
  final Set<String> blocked = {};
  final List<({String convId, int kind, Uint8List data, bool notify})> postedMessages = [];

  @override
  Future<int> putAvatar(Uint8List sealed) async {
    putAvatarCalls++;
    final v = ++nextAvatarVersion;
    serverAvatars['alice'] = (version: v, bytes: sealed);
    if (beforePutAvatarReturns != null) {
      await beforePutAvatarReturns!();
    }
    return v;
  }

  @override
  Future<int> deleteAvatar() async {
    deleteAvatarCalls++;
    if (nextAvatarVersion == 0) return 0;
    if (serverAvatars.remove('alice') != null) {
      return ++nextAvatarVersion;
    }
    return nextAvatarVersion;
  }

  @override
  Future<AvatarDownload> downloadAvatar(String username, {String? ifNoneMatch}) async {
    final canon = username.trim().toLowerCase();
    downloadRequests.add(canon);
    final entry = serverAvatars[canon];
    if (entry == null) return const AvatarNotFound();
    return AvatarDownloaded(version: entry.version, bytes: entry.bytes, etag: '"v${entry.version}"');
  }

  @override
  Future<SettingsWrite> putSettings({required int version, required Uint8List data}) async {
    return SettingsSaved(++nextSettingsVersion);
  }

  @override
  Future<int> postMessage(
    String id,
    int kind,
    Uint8List data, {
    bool notify = false,
    int? baseSeq,
  }) async {
    postedMessages.add((convId: id, kind: kind, data: data, notify: notify));
    return ++nextMsgSeq;
  }

  @override
  Future<void> putArchive(String conversation, List<({int seq, Uint8List data})> entries) async {}

  @override
  Future<void> block(String username) async {
    if (failBlock) throw ApiException(500, 'block failed');
    blocked.add(username.toLowerCase());
  }

  @override
  Future<void> unblock(String username) async => blocked.remove(username.toLowerCase());

  @override
  Future<List<String>> blocks() async => blocked.toList();

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _drainAsync() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late YapCore core;

  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  group('ApiClient avatar endpoints', () {
    test('putAvatar, deleteAvatar, and downloadAvatar (200 / 304 / 404)', () async {
      final seen = <http.Request>[];
      final payload = Uint8List.fromList([1, 2, 3, 4]);
      final api = ApiClient(
        'https://yap.test',
        client: MockClient((r) async {
          seen.add(r);
          if (r.method == 'PUT' && r.url.path == '/api/v1/account/avatar') {
            expect(r.headers['content-type'], 'application/octet-stream');
            expect(r.bodyBytes, payload);
            return http.Response(jsonEncode({'version': 3}), 200);
          }
          if (r.method == 'DELETE' && r.url.path == '/api/v1/account/avatar') {
            return http.Response(jsonEncode({'version': 4}), 200);
          }
          if (r.method == 'GET' && r.url.path == '/api/v1/users/bob/avatar') {
            if (r.headers['if-none-match'] == '"v3"') {
              return http.Response('', 304, headers: {'x-avatar-version': '3'});
            }
            return http.Response.bytes(
              payload,
              200,
              headers: {'x-avatar-version': '3', 'etag': '"v3"'},
            );
          }
          if (r.method == 'GET' && r.url.path == '/api/v1/users/ghost/avatar') {
            return http.Response('', 404);
          }
          return http.Response('unexpected', 500);
        }),
      )..token = 'tok';

      expect(await api.putAvatar(payload), 3);
      expect(await api.deleteAvatar(), 4);

      final dl = await api.downloadAvatar('bob');
      expect(dl, isA<AvatarDownloaded>());
      final ok = dl as AvatarDownloaded;
      expect(ok.version, 3);
      expect(ok.bytes, payload);
      expect(ok.etag, '"v3"');

      final notMod = await api.downloadAvatar('bob', ifNoneMatch: '"v3"');
      expect(notMod, isA<AvatarNotModified>());
      expect((notMod as AvatarNotModified).version, 3);

      final missing = await api.downloadAvatar('ghost');
      expect(missing, isA<AvatarNotFound>());
    });
  });

  group('AvatarRef & Conversation metadata', () {
    test('AvatarRef round-trips active and tombstone forms and rejects malformed inputs', () {
      final k = _key(11);
      final active = AvatarRef(version: 2, key: k);
      expect(active.isRemoved, isFalse);
      final parsedActive = AvatarRef.tryFromJson(active.toJson());
      expect(parsedActive, active);
      expect(parsedActive.hashCode, active.hashCode);

      final removed = AvatarRef(version: 3, key: null);
      expect(removed.isRemoved, isTrue);
      expect(removed.toJson(), {'v': 3, 'rm': true});
      expect(AvatarRef.tryFromJson(removed.toJson()), removed);

      // Invalid payloads rejected cleanly.
      expect(AvatarRef.tryFromJson(null), isNull);
      expect(AvatarRef.tryFromJson('bad'), isNull);
      expect(AvatarRef.tryFromJson({'v': 0, 'rm': true}), isNull);
      expect(AvatarRef.tryFromJson({'v': -1, 'rm': true}), isNull);
      expect(AvatarRef.tryFromJson({'v': '2', 'rm': true}), isNull);
      expect(AvatarRef.tryFromJson({'v': 1}), isNull);
      expect(AvatarRef.tryFromJson({'v': 1, 'k': b64e(Uint8List(16))}), isNull); // wrong key length
      expect(AvatarRef.tryFromJson({'v': 1, 'k': '!!!not-base64!!!'}), isNull);
    });

    test('Conversation persists sharedAvatarVersion as av in metaJson', () {
      final c0 = Conversation(id: newUuid(), peer: 'bob', state: ConversationState.joined);
      expect(c0.metaJson().containsKey('av'), isFalse);

      final c1 = Conversation(
        id: newUuid(),
        peer: 'bob',
        state: ConversationState.joined,
        sharedAvatarVersion: 5,
      );
      final json = c1.metaJson();
      expect(json['av'], 5);
      final restored = Conversation.fromMeta(json);
      expect(restored.sharedAvatarVersion, 5);
    });
  });

  group('AppSettings avatar merge conflict', () {
    test('highest version wins and notifies avatarChanges when own pointer updates', () async {
      final store = MemoryStore();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = _AvatarFakeApi();
      await app.debugActAs('alice');

      var avatarNotifies = 0;
      app.avatarChanges.addListener(() => avatarNotifies++);

      // Start with local v2 marked dirty.
      await app.updateSettings((s) => s.avatar = AvatarRef(version: 2, key: _key(2)));
      expect(app.debugDirtySettingKeys.contains('avatar'), isTrue);

      // Remote v1 is older -> local v2 must win and stay dirty.
      final olderRemote = AppSettings(version: 1, avatar: AvatarRef(version: 1, key: _key(1)));
      await app.debugApplyRemoteSettings(olderRemote);
      expect(app.settings.avatar?.version, 2);
      expect(app.settings.avatar?.key, _key(2));
      expect(app.debugDirtySettingKeys.contains('avatar'), isTrue);

      // Remote v4 is newer -> remote v4 must win, dirty cleared, and avatarChanges notified.
      final beforeNotifies = avatarNotifies;
      final newerRemote = AppSettings(version: 4, avatar: AvatarRef(version: 4, key: _key(4)));
      await app.debugApplyRemoteSettings(newerRemote);
      expect(app.settings.avatar?.version, 4);
      expect(app.settings.avatar?.key, _key(4));
      expect(app.debugDirtySettingKeys.contains('avatar'), isFalse);
      expect(avatarNotifies, greaterThan(beforeNotifies));
    });
  });

  group('setOwnAvatar, removeOwnAvatar & validation', () {
    test('upload, cache, remove with monotonic tombstone, and re-upload', () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      await app.debugActAs('alice');
      app.debugSetHistoryKey(_key(99));

      var notifies = 0;
      app.avatarChanges.addListener(() => notifies++);

      expect(app.hasOwnAvatar, isFalse);
      expect(app.avatarBytesFor('alice'), isNull);

      // 1. Upload v1.
      await app.setOwnAvatar(_validPng);
      expect(api.putAvatarCalls, 1);
      expect(app.hasOwnAvatar, isTrue);
      expect(app.settings.avatar?.version, 1);
      final cached1 = app.avatarBytesFor('alice');
      expect(cached1, isNotNull);
      expect(isValidAvatarMagic(cached1!), isTrue);
      expect(notifies, greaterThan(0));
      // Verify server received ciphertext decryptable with settings.avatar.key.
      final serverBlob = api.serverAvatars['alice']!;
      expect(serverBlob.version, 1);
      final opened = core.blobOpen(app.settings.avatar!.key!, serverBlob.bytes);
      expect(opened, cached1);

      // 2. Remove -> tombstone version strictly greater than v1.
      await app.removeOwnAvatar();
      expect(api.deleteAvatarCalls, 1);
      expect(app.hasOwnAvatar, isFalse);
      expect(app.settings.avatar?.isRemoved, isTrue);
      expect(app.settings.avatar!.version, greaterThan(1));
      expect(app.avatarBytesFor('alice'), isNull);

      // 3. Re-upload -> version advances monotonically again.
      final removedV = app.settings.avatar!.version;
      await app.setOwnAvatar(_validPng);
      expect(api.putAvatarCalls, 2);
      expect(app.hasOwnAvatar, isTrue);
      expect(app.settings.avatar!.version, greaterThan(removedV));
      expect(app.avatarBytesFor('alice'), isNotNull);
    });

    test('P1-1: removeOwnAvatar on fresh account (serverV == 0) leaves settings.avatar null and sends no tombstone',
        () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      await app.debugActAs('alice');
      app.debugSetHistoryKey(_key(98));

      final aliceDev = core.deviceNew('alice/d1');
      app.debugSetDevice(aliceDev);
      final convId = newUuid();
      core.convCreate(aliceDev, uuidBytes(convId));
      final conv = Conversation(
        id: convId,
        peer: 'bob',
        state: ConversationState.joined,
        members: [
          GroupMember(username: 'alice', state: 'joined'),
          GroupMember(username: 'bob', state: 'joined'),
        ],
      );
      app.debugAddConversation(conv);

      var notifies = 0;
      app.avatarChanges.addListener(() => notifies++);

      await app.removeOwnAvatar();
      await _drainAsync();

      expect(api.deleteAvatarCalls, 1);
      expect(app.settings.avatar, isNull);
      expect(app.hasOwnAvatar, isFalse);
      expect(api.postedMessages, isEmpty);
      expect(conv.sharedAvatarVersion, 0);
      expect(notifies, greaterThan(0));
    });

    test('P1-1: duplicate removeOwnAvatar never fabricates version; subsequent setOwnAvatar (v3) is accepted by peers',
        () async {
      final aliceStore = MemoryStore();
      final bobStore = MemoryStore();
      final api = _AvatarFakeApi();

      final alice = YapApp(core: core, store: aliceStore, serverUrl: 'https://yap.test');
      final bob = YapApp(core: core, store: bobStore, serverUrl: 'https://yap.test');
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      alice.api = api;
      bob.api = api;
      await alice.debugActAs('alice');
      await bob.debugActAs('bob');
      alice.debugSetHistoryKey(_key(91));
      bob.debugSetHistoryKey(_key(92));

      final aliceDev = core.deviceNew('alice/d1');
      final bobDev = core.deviceNew('bob/d1');
      alice.debugSetDevice(aliceDev);
      bob.debugSetDevice(bobDev);

      final convId = newUuid();
      final gid = uuidBytes(convId);
      core.convCreate(aliceDev, gid);
      final added = core.convAddMembers(aliceDev, gid, [core.keyPackage(bobDev)]);
      core.convJoin(bobDev, added.welcome, expectedGroupId: gid);

      final members = [
        GroupMember(username: 'alice', state: 'joined'),
        GroupMember(username: 'bob', state: 'joined'),
      ];
      final aliceConv = Conversation(id: convId, peer: 'bob', state: ConversationState.joined, members: members);
      final bobConv = Conversation(id: convId, peer: 'alice', state: ConversationState.joined, members: members);
      alice.debugAddConversation(aliceConv);
      bob.debugAddConversation(bobConv);

      // 1. Alice uploads v1 -> broadcast v1.
      await alice.setOwnAvatar(_validPng);
      await _drainAsync();
      expect(alice.settings.avatar?.version, 1);
      expect(aliceConv.sharedAvatarVersion, 1);
      expect(api.postedMessages.length, 1);

      // 2. Alice removes avatar -> server returns v2 -> broadcast v2 tombstone.
      await alice.removeOwnAvatar();
      await _drainAsync();
      expect(alice.settings.avatar, AvatarRef(version: 2, key: null));
      expect(aliceConv.sharedAvatarVersion, 2);
      expect(api.postedMessages.length, 2);

      // 3. Duplicate removeOwnAvatar -> server idempotently returns v2 -> client MUST stay at v2 (no fabricated v3!).
      await alice.removeOwnAvatar();
      await _drainAsync();
      expect(alice.settings.avatar, AvatarRef(version: 2, key: null));
      expect(aliceConv.sharedAvatarVersion, 2);
      expect(api.postedMessages.length, 2);

      // 4. Alice re-uploads -> server returns v3 -> client cleanly advances & broadcasts v3.
      await alice.setOwnAvatar(_validPng);
      await _drainAsync();
      expect(alice.settings.avatar?.version, 3);
      expect(alice.settings.avatar?.isRemoved, isFalse);
      expect(aliceConv.sharedAvatarVersion, 3);
      expect(api.postedMessages.length, 3);

      // Deliver all 3 MLS messages in order to Bob and verify Bob accepts v3 and decrypts Alice's avatar.
      for (var i = 0; i < api.postedMessages.length; i++) {
        await bob.debugApplyLogEntry(convId, i + 1, api.postedMessages[i].data);
      }
      expect(bob.debugAvatarPointerFor('alice')?.version, 3);
      expect(bob.debugAvatarPointerFor('alice')?.isRemoved, isFalse);
      expect(bob.avatarBytesFor('alice'), isNull);
      await _drainAsync();
      final bobSaw = bob.avatarBytesFor('alice');
      expect(bobSaw, isNotNull);
      expect(bobSaw, alice.avatarBytesFor('alice'));
    });

    test('P2-2: setOwnAvatar does not downgrade settings or cache if a newer version synced while uploading', () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      await app.debugActAs('alice');
      app.debugSetHistoryKey(_key(93));

      // Simulate another device uploading v5 and syncing settings before this tab's v1 putAvatar finishes.
      final newerKey = _key(55);
      api.beforePutAvatarReturns = () async {
        await app.debugApplyRemoteSettings(
          AppSettings(version: 5, avatar: AvatarRef(version: 5, key: newerKey)),
        );
      };

      await app.setOwnAvatar(_validPng);
      expect(app.settings.avatar?.version, 5);
      expect(app.settings.avatar?.key, newerKey);
      // Stale v1 bytes were not written into cache.
      expect(app.debugAvatarCacheCount, 0);
    });

    test('rejects empty, oversized, SVG/XML, and corrupt bytes without uploading', () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      await app.debugActAs('alice');

      await expectLater(app.setOwnAvatar(Uint8List(0)), throwsA(isA<ApiException>()));
      await expectLater(
        app.setOwnAvatar(Uint8List(maxAvatarInputBytes + 1)),
        throwsA(isA<ApiException>()),
      );
      await expectLater(
        app.setOwnAvatar(Uint8List.fromList(utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"></svg>'))),
        throwsA(isA<ApiException>()),
      );
      await expectLater(
        app.setOwnAvatar(Uint8List.fromList(utf8.encode('<?xml version="1.0"?><svg/>'))),
        throwsA(isA<ApiException>()),
      );
      await expectLater(
        app.setOwnAvatar(Uint8List.fromList([0xDE, 0xAD, 0xBE, 0xEF, 1, 2, 3, 4])),
        throwsA(isA<ApiException>()),
      );
      expect(api.putAvatarCalls, 0);
      expect(app.hasOwnAvatar, isFalse);
    });

    test('encodes rectangular image into a center-cropped square within byte limit', () async {
      // Build a 16x8 rectangular PNG via dart:ui.
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec, const ui.Rect.fromLTWH(0, 0, 16, 8));
      canvas.drawRect(const ui.Rect.fromLTWH(0, 0, 16, 8), ui.Paint()..color = const ui.Color(0x8022AAFF));
      final pic = rec.endRecording();
      final img = await pic.toImage(16, 8);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      final rectPng = bd!.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
      img.dispose();
      pic.dispose();

      final encoded = await encodeAvatarImage(rectPng);
      expect(isValidAvatarMagic(encoded), isTrue);
      expect(encoded.length, lessThanOrEqualTo(maxAvatarPlainBytes));

      final codec = await ui.instantiateImageCodec(encoded);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 8);
      expect(frame.image.height, 8);
      frame.image.dispose();
      codec.dispose();
    });
  });

  group('ctl: avatar, MLS sender binding, disk cache, blocking & LRU', () {
    /// Helper creating a real 2-party MLS conversation between `alice` (app) and `bob` (peer device).
    ({Conversation conv, int bobDev, Uint8List gid}) setupPair(YapApp app, String peerName) {
      final aliceDev = core.deviceNew('alice/d1');
      final bobDev = core.deviceNew('$peerName/d1');
      app.debugSetDevice(aliceDev);
      final convId = newUuid();
      final gid = uuidBytes(convId);
      core.convCreate(aliceDev, gid);
      final bobKp = core.keyPackage(bobDev);
      final added = core.convAddMembers(aliceDev, gid, [bobKp]);
      core.convJoin(bobDev, added.welcome, expectedGroupId: gid);
      final conv = Conversation(
        id: convId,
        peer: peerName,
        state: ConversationState.joined,
        members: [
          GroupMember(username: 'alice', state: 'joined'),
          GroupMember(username: peerName, state: 'joined'),
        ],
      );
      app.debugAddConversation(conv);
      return (conv: conv, bobDev: bobDev, gid: gid);
    }

    Uint8List encryptCtl(int senderDev, Uint8List gid, Map<String, dynamic> cd) {
      final payload = jsonEncode({
        'v': 2,
        'ts': DateTime.now().millisecondsSinceEpoch,
        'body': '',
        'ctl': 'avatar',
        'cd': cd,
      });
      return core.convEncrypt(senderDev, gid, Uint8List.fromList(utf8.encode(payload)));
    }

    test('binds to authenticated MLS sender, enforces highest version, and keeps unread/messages clean', () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      await app.debugActAs('alice');
      final pair = setupPair(app, 'bob');
      addTearDown(() => core.deviceFree(pair.bobDev));

      // Bob uploads v2 encrypted with k2 and sends a ctl: 'avatar' containing a forged 'u': 'victim'.
      final k2 = _key(22);
      api.serverAvatars['bob'] = (version: 2, bytes: core.blobSeal(k2, _validPng));
      final ct2 = encryptCtl(pair.bobDev, pair.gid, {...AvatarRef(version: 2, key: k2).toJson(), 'u': 'victim'});
      await app.debugApplyLogEntry(pair.conv.id, 1, ct2);

      // Never stored under 'victim'; strictly bound to MLS-authenticated 'bob'.
      expect(app.debugAvatarPointerFor('victim'), isNull);
      expect(app.debugAvatarPointerFor('bob')?.version, 2);
      // Control message is not added to visible messages and never increments unread.
      expect(pair.conv.messages, isEmpty);
      expect(pair.conv.unread, 0);

      // Lazy load fetches, decrypts, and caches Bob's avatar.
      expect(app.avatarBytesFor('bob'), isNull);
      await _drainAsync();
      expect(app.avatarBytesFor('bob'), _validPng);
      expect(api.downloadRequests, ['bob']);

      // An older v1 control message from Bob must be ignored.
      final k1 = _key(11);
      final ct1 = encryptCtl(pair.bobDev, pair.gid, AvatarRef(version: 1, key: k1).toJson());
      await app.debugApplyLogEntry(pair.conv.id, 2, ct1);
      expect(app.debugAvatarPointerFor('bob')?.version, 2);
      expect(app.avatarBytesFor('bob'), _validPng);

      // A newer v3 removal tombstone evicts Bob's cached bytes.
      final ct3 = encryptCtl(pair.bobDev, pair.gid, AvatarRef(version: 3, key: null).toJson());
      await app.debugApplyLogEntry(pair.conv.id, 3, ct3);
      expect(app.debugAvatarPointerFor('bob')?.isRemoved, isTrue);
      expect(app.avatarBytesFor('bob'), isNull);
    });

    test('blocking evicts cached avatar and refuses fetches; unblocking restores lazy fetch', () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      await app.debugActAs('alice');
      final pair = setupPair(app, 'bob');
      addTearDown(() => core.deviceFree(pair.bobDev));

      final k1 = _key(33);
      api.serverAvatars['bob'] = (version: 1, bytes: core.blobSeal(k1, _validPng));
      await app.debugApplyLogEntry(
        pair.conv.id,
        1,
        encryptCtl(pair.bobDev, pair.gid, AvatarRef(version: 1, key: k1).toJson()),
      );

      // Load into cache first.
      app.avatarBytesFor('bob');
      await _drainAsync();
      expect(app.avatarBytesFor('bob'), _validPng);

      // Block Bob -> immediately evicted, avatarBytesFor returns null and makes 0 new downloads.
      final requestsBeforeBlock = api.downloadRequests.length;
      await app.blockUser('bob');
      expect(app.avatarBytesFor('bob'), isNull);
      await _drainAsync();
      expect(api.downloadRequests.length, requestsBeforeBlock);

      // Unblock Bob -> avatar loads again from disk vault (0 extra network calls!).
      await app.unblockUser('bob');
      expect(app.avatarBytesFor('bob'), isNull); // triggers async disk reload
      await _drainAsync();
      expect(app.avatarBytesFor('bob'), _validPng);
      expect(api.downloadRequests.length, requestsBeforeBlock); // loaded from disk vault!
    });

    test('P2-4: blockUser rollback notifies avatarChanges and restores avatar visibility', () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      await app.debugActAs('alice');
      final pair = setupPair(app, 'bob');
      addTearDown(() => core.deviceFree(pair.bobDev));

      final k1 = _key(34);
      api.serverAvatars['bob'] = (version: 1, bytes: core.blobSeal(k1, _validPng));
      await app.debugApplyLogEntry(
        pair.conv.id,
        1,
        encryptCtl(pair.bobDev, pair.gid, AvatarRef(version: 1, key: k1).toJson()),
      );

      // Load Bob's avatar into memory + disk vault.
      app.avatarBytesFor('bob');
      await _drainAsync();
      expect(app.avatarBytesFor('bob'), _validPng);

      var notifies = 0;
      app.avatarChanges.addListener(() => notifies++);

      // Fail api.block -> rollback must restore unblocked state and notify avatarChanges.
      api.failBlock = true;
      await expectLater(app.blockUser('bob'), throwsA(isA<ApiException>()));
      expect(app.isBlocked('bob'), isFalse);
      // Optimistic block notified once, rollback notified a second time.
      expect(notifies, greaterThanOrEqualTo(2));

      // Avatar reloads cleanly from disk vault after rollback.
      expect(app.avatarBytesFor('bob'), isNull);
      await _drainAsync();
      expect(app.avatarBytesFor('bob'), _validPng);
    });

    test('P2-4: refreshBlocks cross-device unblock notifies avatarChanges and clears backoff', () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      final now = DateTime(2026, 12, 27, 12, 0, 0);
      app.clock = () => now;
      await app.debugActAs('alice');
      final pair = setupPair(app, 'bob');
      addTearDown(() => core.deviceFree(pair.bobDev));

      final k1 = _key(35);
      // First trigger a 404 backoff for Bob before blocking.
      await app.debugApplyLogEntry(
        pair.conv.id,
        1,
        encryptCtl(pair.bobDev, pair.gid, AvatarRef(version: 1, key: k1).toJson()),
      );
      expect(app.avatarBytesFor('bob'), isNull);
      await _drainAsync();
      expect(api.downloadRequests.length, 1);

      // Block Bob on another device, then refreshBlocks picks it up.
      api.blocked.add('bob');
      var notifies = 0;
      app.avatarChanges.addListener(() => notifies++);
      await app.refreshBlocks();
      expect(app.isBlocked('bob'), isTrue);
      expect(notifies, 1);

      // Now Bob uploads his avatar and is unblocked on another device; refreshBlocks must
      // clear backoff and notify avatarChanges even though nothing was evicted from cache.
      api.serverAvatars['bob'] = (version: 1, bytes: core.blobSeal(k1, _validPng));
      api.blocked.remove('bob');
      await app.refreshBlocks();
      expect(app.isBlocked('bob'), isFalse);
      expect(notifies, 2);

      // Immediate fetch succeeds without waiting for the 60s error backoff.
      expect(app.avatarBytesFor('bob'), isNull);
      await _drainAsync();
      expect(api.downloadRequests.length, 2);
      expect(app.avatarBytesFor('bob'), _validPng);
    });

    test('LRU memory cache evicts oldest entries past 64 avatars', () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      await app.debugActAs('alice');

      final conv = Conversation(id: newUuid(), peer: 'group', state: ConversationState.joined, kind: 'group');
      app.debugAddConversation(conv);

      // Feed 70 distinct peer avatar pointers via archive rows and trigger lazy loads.
      for (var i = 0; i < 70; i++) {
        final peer = 'user$i';
        final k = _key(i + 1);
        api.serverAvatars[peer] = (version: 1, bytes: core.blobSeal(k, _validPng));
        app.debugApplyArchiveRow(conv.id, i + 1, {
          'f': 'them',
          'u': peer,
          'c': 'avatar',
          'd': AvatarRef(version: 1, key: k).toJson(),
          't': DateTime.now().millisecondsSinceEpoch,
          'x': '',
        });
        app.avatarBytesFor(peer);
      }
      await _drainAsync();
      await _drainAsync();

      expect(app.debugAvatarCacheCount, lessThanOrEqualTo(64));
      // Most recently loaded user is in memory; oldest user0 was evicted from memory LRU.
      expect(app.avatarBytesFor('user69'), _validPng);
      // Calling avatarBytesFor('user0') returns null synchronously on LRU miss (and schedules reload).
      expect(app.avatarBytesFor('user0'), isNull);
    });

    test('server version ahead of pointer triggers short backoff and recovers when newer ctl arrives', () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      var now = DateTime(2026, 12, 27, 12, 0, 0);
      app.clock = () => now;
      await app.debugActAs('alice');
      final pair = setupPair(app, 'bob');
      addTearDown(() => core.deviceFree(pair.bobDev));

      // Server already has v2, but Alice only received ctl: 'avatar' for v1.
      final k1 = _key(41);
      final k2 = _key(42);
      api.serverAvatars['bob'] = (version: 2, bytes: core.blobSeal(k2, _validPng));
      await app.debugApplyLogEntry(
        pair.conv.id,
        1,
        encryptCtl(pair.bobDev, pair.gid, AvatarRef(version: 1, key: k1).toJson()),
      );

      // First fetch hits version mismatch (2 != 1) -> backs off for 15s.
      expect(app.avatarBytesFor('bob'), isNull);
      await _drainAsync();
      expect(api.downloadRequests.length, 1);
      expect(app.avatarBytesFor('bob'), isNull);

      // Within 15s, repeated calls do not hammer the server.
      now = now.add(const Duration(seconds: 10));
      expect(app.avatarBytesFor('bob'), isNull);
      await _drainAsync();
      expect(api.downloadRequests.length, 1);

      // Once v2 ctl arrives, backoff is cleared immediately and avatar loads & decrypts.
      await app.debugApplyLogEntry(
        pair.conv.id,
        2,
        encryptCtl(pair.bobDev, pair.gid, AvatarRef(version: 2, key: k2).toJson()),
      );
      expect(app.avatarBytesFor('bob'), isNull);
      await _drainAsync();
      expect(api.downloadRequests.length, 2);
      expect(app.avatarBytesFor('bob'), _validPng);
    });
  });

  group('Eligible-chat broadcast gating', () {
    test('never sends ctl: avatar to unaccepted, invited, declined, or stale chats; sends once to accepted chat',
        () async {
      final store = MemoryStore();
      final api = _AvatarFakeApi();
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.api = api;
      await app.debugActAs('alice');
      app.debugSetHistoryKey(_key(55));

      final aliceDev = core.deviceNew('alice/d1');
      app.debugSetDevice(aliceDev);

      Conversation makeConv(String peer, ConversationState state, List<GroupMember> members, {bool stale = false}) {
        final id = newUuid();
        final gid = uuidBytes(id);
        core.convCreate(aliceDev, gid);
        final c = Conversation(
          id: id,
          peer: peer,
          state: state,
          stale: stale,
          members: members,
        );
        app.debugAddConversation(c);
        return c;
      }

      // 1. Unaccepted outgoing DM (peer is still 'invited') -> MUST NOT receive ctl: avatar.
      final unacceptedDm = makeConv('bob', ConversationState.joined, [
        GroupMember(username: 'alice', state: 'joined'),
        GroupMember(username: 'bob', state: 'invited'),
      ]);

      // 2. Incoming DM request (we are 'invited') -> MUST NOT receive ctl: avatar.
      final invitedDm = makeConv('dave', ConversationState.invited, [
        GroupMember(username: 'alice', state: 'invited'),
        GroupMember(username: 'dave', state: 'joined'),
      ]);

      // 3. Declined DM -> MUST NOT receive ctl: avatar.
      final declinedDm = makeConv('eve', ConversationState.declined, [
        GroupMember(username: 'alice', state: 'joined'),
        GroupMember(username: 'eve', state: 'declined'),
      ]);

      // 4. Stale chat -> MUST NOT receive ctl: avatar.
      final staleChat = makeConv('frank', ConversationState.joined, [
        GroupMember(username: 'alice', state: 'joined'),
        GroupMember(username: 'frank', state: 'joined'),
      ], stale: true);

      // 5. Eligible accepted DM -> SHOULD receive ctl: avatar.
      final acceptedDm = makeConv('carol', ConversationState.joined, [
        GroupMember(username: 'alice', state: 'joined'),
        GroupMember(username: 'carol', state: 'joined'),
      ]);

      await app.setOwnAvatar(_validPng);
      await _drainAsync();

      expect(api.postedMessages.length, 1);
      expect(api.postedMessages.single.convId, acceptedDm.id);
      expect(api.postedMessages.single.notify, isFalse);
      expect(acceptedDm.sharedAvatarVersion, 1);

      expect(unacceptedDm.sharedAvatarVersion, 0);
      expect(invitedDm.sharedAvatarVersion, 0);
      expect(declinedDm.sharedAvatarVersion, 0);
      expect(staleChat.sharedAvatarVersion, 0);

      // Re-running broadcast does not send duplicate ctl: avatar for the same version.
      await app.debugShareOwnAvatarToEligibleChats();
      expect(api.postedMessages.length, 1);
    });
  });
}
