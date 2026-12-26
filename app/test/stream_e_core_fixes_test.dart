// Targeted unit tests for Stream E: typing seq reset & multi-device, Welcome group_id mismatch,
// poison-pill JSON handling, deleted 1:1 re-messaging (findExistingDirectId), unread count on
// already-read expiry/hide, strip_metadata truncated GIF & JPEG 0xFF fill bytes, exportData group
// sender, logout/_teardownSession cleanup, scoped notifiers, native file vault migration,
// per-account push & terms, optimistic blocking, call cancellation/controls, and new API routes.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/audio/message_sounds.dart';
import 'package:yappitron/src/calls/call_keys.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/data/local_store_io.dart' as io_store;
import 'package:yappitron/src/push/push_base.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/call_session.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings.dart';
import 'package:yappitron/src/state/settings_device.dart';
import 'package:yappitron/src/state/strip_metadata.dart';

import 'calls_fakes.dart';

class _TestRegistrar implements PushRegistrar {
  int unsubscribed = 0;

  @override
  bool get supported => true;

  @override
  Future<PushPermission> permission() async => PushPermission.granted;

  @override
  Future<PushRegistration?> subscribe(PushConfig cfg) async =>
      const WebPushRegistration(endpoint: 'https://push.test/x', p256dh: 'PK', auth: 'AU');

  @override
  Future<void> unsubscribe() async => unsubscribed++;

  @override
  Stream<String> get onOpenChat => const Stream.empty();

  @override
  Stream<PushRegistration> get onRefresh => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  ({YapApp app, int alice, int bob1, int bob2, String convId, Uint8List gid, MemoryStore store})
      makePair({String? id}) {
    final convId = id ?? newUuid();
    final gid = uuidBytes(convId);
    final alice = core.deviceNew('alice/d1');
    final bob1 = core.deviceNew('bob/phone');
    final bob2 = core.deviceNew('bob/web');
    core.convCreate(alice, gid);
    final added = core.convAddMembers(alice, gid, [core.keyPackage(bob1), core.keyPackage(bob2)]);
    core.convJoin(bob1, added.welcome);
    core.convJoin(bob2, added.welcome);

    final store = MemoryStore();
    final app = YapApp(core: core, store: store, serverUrl: 'http://127.0.0.1:9');
    app.username = 'alice';
    app.phase = Phase.signedIn;
    app.debugSetDevice(alice);
    app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 5)));
    app.debugAddConversation(Conversation(id: convId, peer: 'bob', state: ConversationState.joined));
    app.notifyListeners();
    return (app: app, alice: alice, bob1: bob1, bob2: bob2, convId: convId, gid: gid, store: store);
  }

  group('typing seq reset and multi-device', () {
    test('keys typingSeqIn by full sender/device-id so two devices of the same peer do not collide', () {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob1);
        core.deviceFree(h.bob2);
      });
      final c = h.app.conversation(h.convId)!;

      // bob/phone sends seq 50
      final fPhone = b64e(core.typingSeal(h.bob1, h.gid, 50, 'from phone'));
      h.app.debugHandleTyping(h.convId, fPhone);
      expect(c.liveDraft, 'from phone');
      expect(c.typingSeqIn['bob/phone'], 50);

      // bob/web sends seq 1 — must NOT be dropped even though 1 <= 50!
      final fWeb = b64e(core.typingSeal(h.bob2, h.gid, 1, 'from web'));
      h.app.debugHandleTyping(h.convId, fWeb);
      expect(c.liveDraft, 'from web');
      expect(c.typingSeqIn['bob/web'], 1);
      expect(c.typingSeqIn['bob/phone'], 50);
    });

    testWidgets('6-second typing expiry timer clears typingSeqIn so peer reload accepts seq 0 again', (tester) async {
      final h = makePair();
      try {
        final c = h.app.conversation(h.convId)!;

        // Peer types up to seq 50
        h.app.debugHandleTyping(h.convId, b64e(core.typingSeal(h.bob1, h.gid, 50, 'before reload')));
        expect(c.liveDraft, 'before reload');
        expect(c.typingSeqIn['bob/phone'], 50);

        // Wait past the 6-second expiry window
        await tester.pump(const Duration(seconds: 7));
        expect(c.liveDraft, isNull);
        expect(c.typingSeqIn['bob/phone'], isNull, reason: 'seq counter cleared on idle expiry');

        // Peer reloads and starts fresh at seq 0 -> accepted immediately!
        h.app.debugHandleTyping(h.convId, b64e(core.typingSeal(h.bob1, h.gid, 0, 'after reload')));
        expect(c.liveDraft, 'after reload');
        expect(c.typingSeqIn['bob/phone'], 0);
      } finally {
        h.app.dispose();
        core.deviceFree(h.bob1);
        core.deviceFree(h.bob2);
      }
    });
  });

  group('Welcome group_id mismatch', () {
    test('rejects a Welcome whose MLS group_id does not match convId without saving device or adding chat', () async {
      final realConvId = newUuid();
      final spoofedConvId = newUuid();
      final realGid = uuidBytes(realConvId);

      final alice = core.deviceNew('alice/a1');
      final bob = core.deviceNew('bob/b1');
      core.convCreate(alice, realGid);
      final kpBob = core.keyPackage(bob);
      final added = core.convAddMembers(alice, realGid, [kpBob]);

      final store = MemoryStore();
      var deletedWelcomes = 0;
      final app = YapApp(core: core, store: store, serverUrl: 'https://yap.test');
      app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.url.path == '/api/v1/conversations') {
            return http.Response(
              jsonEncode({
                'conversations': [
                  {
                    'id': spoofedConvId,
                    'state': 'invited',
                    'last_seq': 0,
                    'kind': 'dm',
                    'members': [
                      {'username': 'alice', 'state': 'joined'},
                      {'username': 'bob', 'state': 'invited'},
                    ],
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (req.method == 'DELETE' && req.url.path.startsWith('/api/v1/welcomes/')) {
            deletedWelcomes++;
            return http.Response('', 204);
          }
          return http.Response('{}', 200);
        }),
      );
      app.username = 'bob';
      app.phase = Phase.signedIn;
      app.debugSetDevice(bob);
      app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 9)));

      final errors = <Object>[];
      app.onBackgroundError = (e, _) => errors.add(e);

      await app.debugHandleWelcome(42, spoofedConvId, added.welcome, 0);

      expect(app.conversation(spoofedConvId), isNull, reason: 'mismatched conversation must not be added');
      expect(await store.getBytes('device.bob'), isNull, reason: 'device state must not be saved on mismatch');
      expect(await store.getBytes('convs.bob'), isNull, reason: 'conversations must not be saved on mismatch');
      expect(deletedWelcomes, 0);
      expect(errors, isNotEmpty);

      app.dispose();
      core.deviceFree(alice);
    });
  });

  group('poison-pill JSON handling', () {
    test('malformed peer payloads render (unsupported message) and still advance lastSeq', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob1);
        core.deviceFree(h.bob2);
      });
      final c = h.app.conversation(h.convId)!;

      Future<void> sendRaw(int seq, String rawJson) async {
        final ct = core.convEncrypt(h.bob1, h.gid, Uint8List.fromList(utf8.encode(rawJson)));
        await h.app.debugApplyLogEntry(h.convId, seq, ct);
      }

      // 1. JSON array instead of object (TypeError)
      await sendRaw(1, '[1, 2, 3]');
      // 2. Wrong types for ts and body (TypeError / FormatException)
      await sendRaw(2, jsonEncode({'ts': 'not-an-int', 'body': 12345}));
      // 3. Out-of-range millisecond timestamp (ArgumentError)
      await sendRaw(3, jsonEncode({'ts': 999999999999999999, 'body': 'boom'}));
      // 4. Subsequent valid message still decrypts and arrives in order
      await sendRaw(4, jsonEncode({'ts': 1800000000000, 'body': 'still alive'}));

      expect(c.lastSeq, 4);
      expect(c.messages.map((m) => m.text).toList(), [
        '(unsupported message)',
        '(unsupported message)',
        '(unsupported message)',
        'still alive',
      ]);
    });

    test('malformed archive rows are skipped safely without throwing', () {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob1);
        core.deviceFree(h.bob2);
      });
      final c = h.app.conversation(h.convId)!;

      // Bad timestamp type, out-of-range timestamp, non-string body
      h.app.debugApplyArchiveRow(h.convId, 1, {'f': 'them', 't': 'bad', 'x': 'hi'});
      h.app.debugApplyArchiveRow(h.convId, 2, {'f': 'them', 't': 999999999999999999, 'x': 'hi'});
      h.app.debugApplyArchiveRow(h.convId, 3, {'f': 'them', 't': 1800000000000, 'x': 42});
      h.app.debugApplyArchiveRow(h.convId, 4, {'f': 'them', 'u': 'bob', 't': 1800000000000, 'x': 'ok', 'ed': true});
      h.app.debugApplyArchiveRow(h.convId, 5, {'f': 'them', 'u': 'bob', 't': 1800000001000, 'x': 'secret', 'rt': true});

      expect(c.messages.map((m) => m.seq).toList(), [4, 5]);
      expect(c.messageAt(4)!.edited, isTrue);
      expect(c.messageAt(5)!.retracted, isTrue);
      expect(c.messageAt(5)!.text, '');
    });
  });

  group('deleted 1:1 re-messaging (findExistingDirectId)', () {
    test('finds deleted 1:1 chat and startConversation reopens it instead of throwing', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob1);
        core.deviceFree(h.bob2);
      });
      final c = h.app.conversation(h.convId)!;
      c.addMessage(ChatMessage(seq: 1, mine: false, time: DateTime(2026, 12, 20), text: 'old', sender: 'bob'));
      c.lastSeq = 1;

      // Mark chat deleted locally up to seq 1
      h.app.settings = AppSettings(chatPrefs: {h.convId: const ChatPref(deletedUpTo: 1)});
      expect(h.app.chatList, isEmpty, reason: 'deleted chat is hidden from chatList');

      expect(h.app.findExistingDirectId('Bob'), h.convId);
      // Re-starting a conversation with bob returns the existing id cleanly
      final reopened = await h.app.startConversation('bob');
      expect(reopened, h.convId);

      // Stale or declined chats are NOT returned
      c.stale = true;
      expect(h.app.findExistingDirectId('bob'), isNull);
    });
  });

  group('unread count on already-read expiry and hide', () {
    test('deleting or expiring an already-read message does not decrement unread for newer unread messages', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob1);
        core.deviceFree(h.bob2);
      });
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((_) async => http.Response('', 204)),
      );
      final c = h.app.conversation(h.convId)!;
      final past = DateTime.now().subtract(const Duration(seconds: 120));
      final now = DateTime.now();

      // Messages 1 & 2 were already read; only message 3 is unread (c.unread == 1).
      c.addMessage(ChatMessage(seq: 1, mine: false, time: past, text: 'already read expired', sender: 'bob', ex: 60));
      c.addMessage(ChatMessage(seq: 2, mine: false, time: now, text: 'already read kept', sender: 'bob'));
      c.addMessage(ChatMessage(seq: 3, mine: false, time: now, text: 'unread latest', sender: 'bob'));
      c.unread = 1;

      // Expiring seq 1 (already read) must leave unread == 1
      await h.app.debugSweepExpired();
      expect(c.messageAt(1), isNull);
      expect(c.unread, 1, reason: 'already-read expired message must not reduce unread');

      // Hiding seq 2 (already read) must leave unread == 1
      await h.app.deleteMessageForMe(h.convId, 2);
      expect(c.messageAt(2), isNull);
      expect(c.unread, 1, reason: 'already-read hidden message must not reduce unread');

      // Hiding seq 3 (the actual unread message) DOES reduce unread to 0
      await h.app.deleteMessageForMe(h.convId, 3);
      expect(c.unread, 0);
    });
  });

  group('strip_metadata bug fixes', () {
    test('truncated GIF with global color table past buffer length returns bytes safely without RangeError', () {
      // GIF89a header (13 bytes) with GCT flag (0x80) and size bits 0x07 => 768-byte table,
      // but total buffer is only 15 bytes!
      final truncatedGif = Uint8List.fromList([
        ...'GIF89a'.codeUnits,
        1, 0, 1, 0, // width, height
        0x87, // GCT present, 256 colors (768 bytes)
        0, 0, // bg, aspect
        0x00, 0x00, // truncated table
      ]);
      final out = stripImageMetadata(truncatedGif);
      expect(identical(out, truncatedGif), isTrue);
    });

    test('JPEG with 0xFF fill bytes before APP1 EXIF preserves orientation while stripping GPS/camera', () {
      // Build a minimal JPEG with: SOI, extra 0xFF fill byte before APP1 EXIF (orientation 6 + junk), SOS, EOI
      final tiff = <int>[
        0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, // MM, 42, IFD0 offset 8
        0x00, 0x01, // 1 entry
        0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x00, 0x06, 0x00, 0x00, // orientation = 6
        0x00, 0x00, 0x00, 0x00, // no next IFD
        ...'SECRET_GPS_CAMERA_INFO'.codeUnits,
      ];
      final exifPayload = [...'Exif'.codeUnits, 0, 0, ...tiff];
      final app1Len = exifPayload.length + 2;
      final jpeg = Uint8List.fromList([
        0xFF, 0xD8, // SOI
        0xFF, 0xFF, 0xE1, (app1Len >> 8) & 0xFF, app1Len & 0xFF, ...exifPayload, // 0xFF fill byte + APP1
        0xFF, 0xDA, 0x00, 0x02, // SOS
        0x00, 0xFF, 0xD9, // scan + EOI
      ]);

      final stripped = stripImageMetadata(jpeg);
      expect(utf8.decode(stripped, allowMalformed: true).contains('SECRET_GPS_CAMERA_INFO'), isFalse);
      // Minimal EXIF block with orientation 6 must still be preserved!
      expect(stripped.length, greaterThan(10));
      var foundOrientation6 = false;
      for (var i = 0; i + 11 < stripped.length; i++) {
        if (stripped[i] == 0x01 &&
            stripped[i + 1] == 0x12 &&
            stripped[i + 8] == 0x00 &&
            stripped[i + 9] == 0x06) {
          foundOrientation6 = true;
          break;
        }
      }
      expect(foundOrientation6, isTrue, reason: 'EXIF orientation=6 survived 0xFF fill byte');
    });
  });

  group('exportData group sender', () {
    test('uses actual message sender in group chats instead of concatenated peer string', () async {
      final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'https://yap.test');
      addTearDown(app.dispose);
      app.username = 'alice';
      final group = Conversation(
        id: newUuid(),
        peer: 'bob, carol',
        state: ConversationState.joined,
        kind: 'group',
        name: 'Team',
      );
      final t = DateTime.utc(2026, 12, 20, 12);
      group.addMessage(ChatMessage(seq: 1, mine: true, time: t, text: 'hey', sender: 'alice'));
      group.addMessage(ChatMessage(seq: 2, mine: false, time: t, text: 'hi from bob', sender: 'bob'));
      group.addMessage(ChatMessage(seq: 3, mine: false, time: t, text: 'hi from carol', sender: 'carol'));
      group.addMessage(ChatMessage(seq: 4, mine: false, time: t, text: 'legacy no sender', sender: ''));
      app.debugAddConversation(group);

      final exported = jsonDecode(await app.exportData()) as Map<String, dynamic>;
      final msgs = ((exported['chats'] as List).single as Map)['messages'] as List;
      expect(msgs.map((m) => (m as Map)['from']).toList(), ['alice', 'bob', 'carol', 'bob, carol']);
    });
  });

  group('_teardownSession and logout cleanup', () {
    test('logout calls api.logout, unsubscribes push, deletes voip, tears down calls, caches and timers', () async {
      final h = makePair();
      final requests = <String>[];
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          requests.add('${req.method} ${req.url.path}');
          return http.Response('', 204);
        }),
      )..token = 'tok-123';
      final registrar = _TestRegistrar();
      h.app.push.registrar = registrar;
      await h.app.device.setActiveUser('alice');
      await h.app.device.setPushOnHere(true);

      // Populate active call, failed call, ongoing call, ring timer, busy, pendingPreview
      final media = FakeCallMedia();
      final callIdBytes = Uint8List.fromList(List.generate(16, (i) => i + 1));
      final callId = encodeCallId(callIdBytes);
      final session = CallSession(
        conversationId: h.convId,
        callId: callId,
        callIdBytes: callIdBytes,
        groupId: h.gid,
        startedByMe: true,
        media: media,
      );
      h.app.calls.session = session;
      h.app.calls.failed = session;
      h.app.calls.ongoingByChat[h.convId] = OngoingCall(callId: callId, updatedAt: DateTime.now());
      h.app.calls.ringTimers[h.convId] = Timer(const Duration(seconds: 30), () {});
      h.app.busy.add(h.convId);
      h.app.pendingPreview.value = PendingPreview(url: 'https://example.com', skip: () {});

      await h.app.logout();

      expect(h.app.phase, Phase.signedOut);
      expect(h.app.username, isNull);
      expect(h.app.api.token, isNull);
      expect(h.app.calls.session, isNull);
      expect(h.app.calls.failed, isNull);
      expect(h.app.calls.ongoingByChat, isEmpty);
      expect(h.app.calls.ringTimers, isEmpty);
      expect(media.log, contains('close'));
      expect(h.app.busy, isEmpty);
      expect(h.app.pendingPreview.value, isNull);
      expect(registrar.unsubscribed, 1);
      expect(h.app.device.pushOnHere, isFalse);
      expect(requests, containsAll(['DELETE /api/v1/push/subscription', 'DELETE /api/v1/push/voip', 'POST /api/v1/logout']));

      h.app.dispose();
      core.deviceFree(h.bob1);
      core.deviceFree(h.bob2);
    });
  });

  group('scoped notifiers and Conversation.revision', () {
    test('typing fires typingChanges only; messages fire messagesChanges & chatListChanges; calls fire callChanges; PIN fires lockChanges', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob1);
        core.deviceFree(h.bob2);
      });
      final app = h.app;
      final c = app.conversation(h.convId)!;
      final rev0 = c.revision;

      var rootHits = 0;
      var callHits = 0;
      var lockHits = 0;
      var listHits = 0;
      var msgHits = 0;
      var typingHits = 0;

      app.rootChanges.addListener(() => rootHits++);
      app.callChanges.addListener(() => callHits++);
      app.lockChanges.addListener(() => lockHits++);
      app.chatListChanges.addListener(() => listHits++);
      app.messagesChanges(h.convId).addListener(() => msgHits++);
      app.typingChanges(h.convId).addListener(() => typingHits++);

      // 1. Live typing must ONLY fire typingChanges (and NOT bump c.revision)
      app.debugHandleTyping(h.convId, b64e(core.typingSeal(h.bob1, h.gid, 1, 'hello...')));
      expect(typingHits, 1);
      expect(c.revision, rev0, reason: 'typing never increments Conversation.revision');
      expect(msgHits, 0);
      expect(callHits, 0);
      expect(lockHits, 0);
      expect(listHits, 0);
      expect(rootHits, 0);

      // 2. Incoming message increments revision and fires messagesChanges + chatListChanges, NOT callChanges/lockChanges/rootChanges
      final ct = core.convEncrypt(
        h.bob1,
        h.gid,
        Uint8List.fromList(utf8.encode(jsonEncode({'ts': 1800000000000, 'body': 'real msg'}))),
      );
      await app.debugApplyLogEntry(h.convId, 1, ct);
      expect(c.revision, greaterThan(rev0));
      expect(msgHits, 1);
      expect(listHits, 1);
      expect(callHits, 0);
      expect(lockHits, 0);
      expect(rootHits, 0);

      // 3. Call state update fires callChanges ONLY
      app.callsOnControl(
        c,
        ChatMessage(
          seq: 2,
          mine: false,
          time: DateTime.now(),
          text: '',
          sender: 'bob',
          ctl: 'call',
          data: {'id': encodeCallId(Uint8List.fromList(List.generate(16, (i) => i))), 'e': 'start'},
        ),
        live: true,
      );
      expect(callHits, greaterThan(0));
      expect(msgHits, 1);
      expect(listHits, 1);
      expect(lockHits, 0);
      expect(rootHits, 0);

      // 4. Setting a PIN fires lockChanges ONLY (via device listener)
      await app.device.setPin('1234');
      expect(lockHits, 1);
      expect(msgHits, 1);
      expect(listHits, 1);
      expect(rootHits, 0);
    });
  });

  group('native file vault and legacy migration', () {
    test('writes raw binary files, migrates base64 SharedPreferences on read, and cleans up on delete', () async {
      SharedPreferences.setMockInitialValues({
        'convs.alice': base64.encode([10, 20, 30, 40]),
      });
      final prefs = await SharedPreferences.getInstance();
      final tmpDir = await Directory.systemTemp.createTemp('yap_vault_test_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });

      final store = io_store.PlatformStore.forTesting(prefs: prefs, vaultDir: tmpDir);

      // Migrates legacy base64 from SharedPreferences into file vault and removes old pref key
      final migrated = await store.getBytes('convs.alice');
      expect(migrated, Uint8List.fromList([10, 20, 30, 40]));
      expect(prefs.containsKey('convs.alice'), isFalse);
      expect((await tmpDir.list().toList()), hasLength(1));

      // Fresh write & read
      final payload = Uint8List.fromList(List.generate(256, (i) => i));
      await store.putBytes('msgs.alice.chat-1', payload);
      expect(await store.getBytes('msgs.alice.chat-1'), payload);

      // Delete removes file and pref
      await store.delete('msgs.alice.chat-1');
      expect(await store.getBytes('msgs.alice.chat-1'), isNull);
    });
  });

  group('device settings scoping and terms', () {
    test('pushOnHere is scoped per username with legacy migration and termsAccepted persists', () async {
      final store = MemoryStore();
      await store.putString('device.push', '1');
      final device = DeviceSettings(
        store: store,
        derive: core.deriveKey,
        kdfSlow: core.kdfSlowAsync,
      );
      await device.load();
      expect(device.termsAccepted, isFalse);

      await device.acceptTerms();
      expect(device.termsAccepted, isTrue);
      expect(device.termsAcceptedVersion, DeviceSettings.currentTermsVersion);

      // First user migrates legacy `device.push`
      await device.setActiveUser('alice');
      expect(device.pushOnHere, isTrue);
      expect(await store.getString('device.push'), isNull);

      // Second user starts clean without inheriting Alice's opt-in
      await device.setActiveUser('bob');
      expect(device.pushOnHere, isFalse);

      await device.setActiveUser('alice');
      expect(device.pushOnHere, isTrue);
    });
  });

  group('optimistic blocking and API additions', () {
    test('blockUser optimistically dismisses incoming call and rolls back on server failure', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob1);
        core.deviceFree(h.bob2);
      });
      final c = h.app.conversation(h.convId)!;
      c.incomingCall = IncomingCall(callId: 'c1', from: 'bob', at: DateTime.now());
      final gate = Completer<http.Response>();
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((_) => gate.future),
      );

      final fut = h.app.blockUser('bob');
      // Immediately reflected before server responds!
      expect(h.app.isBlocked('bob'), isTrue);
      expect(c.incomingCall, isNull);

      gate.complete(http.Response(jsonEncode({'error': 'server error'}), 500));
      await expectLater(fut, throwsA(isA<ApiException>()));
      expect(h.app.isBlocked('bob'), isFalse, reason: 'rolled back on failure');
    });

    test('new API endpoints send expected methods, paths, and JSON bodies', () async {
      final seen = <({String method, String path, Object? body})>[];
      final api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          final body = req.body.isEmpty ? null : jsonDecode(req.body);
          seen.add((method: req.method, path: req.url.path, body: body));
          if (req.url.path == '/api/v1/reports') {
            return http.Response(jsonEncode({'id': 'rep-1'}), 201);
          }
          if (req.url.path.endsWith('/call')) {
            return http.Response(jsonEncode({'token': 'tok', 'url': '/'}), 200);
          }
          return http.Response('', 204);
        }),
      );

      await api.logout();
      final repId = await api.submitReport(
        reason: 'spam',
        targetUsername: 'mallory',
        conversationId: 'c1',
        messageSeq: 7,
        details: 'unsolicited',
        excerpt: 'buy now',
      );
      expect(repId, 'rep-1');
      await api.putVoipPush(token: 'deadbeef', sandbox: true, showSender: true);
      await api.deleteVoipPush();
      await api.startCall('c1', 'call-123', video: true);
      await api.cancelCall('c1', 'call-123');
      await api.deleteArchiveAll('c1');

      expect(seen.map((e) => '${e.method} ${e.path}').toList(), [
        'POST /api/v1/logout',
        'POST /api/v1/reports',
        'PUT /api/v1/push/voip',
        'DELETE /api/v1/push/voip',
        'POST /api/v1/conversations/c1/call',
        'POST /api/v1/conversations/c1/call/cancel',
        'DELETE /api/v1/archive/c1',
      ]);
      expect(seen[1].body, {
        'reason': 'spam',
        'target_username': 'mallory',
        'conversation_id': 'c1',
        'message_seq': 7,
        'details': 'unsolicited',
        'excerpt': 'buy now',
      });
      expect(seen[2].body, {'token': 'deadbeef', 'sandbox': true, 'show_sender': true});
      expect(seen[4].body, {'call_id': 'call-123', 'video': true});
      expect(seen[5].body, {'call_id': 'call-123'});
      expect(seen[6].body, {'all': true});
    });

    test('callRingtone produces a valid local PCM WAV buffer', () {
      final wav = callRingtone();
      final data = ByteData.sublistView(wav);
      expect(String.fromCharCodes(wav.take(4)), 'RIFF');
      expect(String.fromCharCodes(wav.skip(8).take(4)), 'WAVE');
      expect(data.getUint32(4, Endian.little), wav.length - 8);
      expect(data.getUint32(40, Endian.little), wav.length - 44);
      expect(wav.length, greaterThan(44));
    });
  });

  group('call controls and cancellation fixes', () {
    test('toggleSpeakerphone, switchCamera, 429 tolerance, and cancelCall on unanswered hangup', () async {
      final h = makePair();
      addTearDown(() {
        h.app.dispose();
        core.deviceFree(h.bob1);
        core.deviceFree(h.bob2);
      });
      final cancelled = <String>[];
      var activeStatus = 200;
      h.app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.url.path.endsWith('/call/active')) {
            if (activeStatus == 429) return http.Response('{"error":"slow down"}', 429);
            return http.Response(jsonEncode({'call_id': null}), 200);
          }
          if (req.url.path.endsWith('/call')) {
            return http.Response(jsonEncode({'token': 't', 'url': '/'}), 200);
          }
          if (req.url.path.endsWith('/call/cancel')) {
            cancelled.add((jsonDecode(req.body) as Map)['call_id'] as String);
            return http.Response('', 204);
          }
          if (req.url.path.endsWith('/messages')) {
            return http.Response(jsonEncode({'seq': 1}), 200);
          }
          return http.Response('', 204);
        }),
      );
      h.app.calls.enabled = true;
      final media = FakeCallMedia()..canSwitchCameraValue = true;
      h.app.calls.mediaFactory = () => media;
      final c = h.app.conversation(h.convId)!;

      // 429 on background active-call check must NOT permanently poison activeCallLookupFailed
      activeStatus = 429;
      await h.app.refreshActiveCall(c.id, force: true);
      expect(h.app.calls.activeCallLookupFailed, isNot(contains(c.id)));

      activeStatus = 200;
      await h.app.startCall(c, video: true);
      final s = h.app.activeCall!;
      expect(s.speakerphone, isTrue);
      expect(s.canFlipCamera, isTrue);

      await h.app.toggleSpeakerphone();
      expect(s.speakerphone, isFalse);
      expect(media.log, contains('speaker:false'));

      await h.app.switchCamera();
      expect(media.log, contains('switchCamera'));

      // Hang up before any remote peer joined -> calls /call/cancel!
      final startedId = s.callId;
      await h.app.leaveCall();
      expect(cancelled, [startedId]);
    });
  });
}
