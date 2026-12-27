// Call state with the real core and a fake media layer: key rotation order, removal, and rings.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/calls/call_keys.dart';
import 'package:yappitron/src/calls/livekit_media.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/platform/native_call_bridge.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/call_session.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings.dart';

import 'calls_fakes.dart';

class _FakeNativeCallBridge extends NativeCallBridge {
  final _incoming = StreamController<NativeIncomingCallEvent>.broadcast();
  final _activated = StreamController<void>.broadcast();
  final _deactivated = StreamController<void>.broadcast();
  final List<String> dismissedUuids = [];
  final List<String> outgoingCalls = [];

  @override
  bool get isSupported => true;

  @override
  bool get callKitEnabled => true;

  @override
  Stream<NativeIncomingCallEvent> get onIncomingCall => _incoming.stream;

  @override
  Stream<void> get onAudioSessionActivated => _activated.stream;

  @override
  Stream<void> get onAudioSessionDeactivated => _deactivated.stream;

  @override
  Future<NativeLaunchCall?> init() async => null;

  @override
  Future<void> reportOutgoingCall({
    required String uuid,
    required String convId,
    required String callId,
    required String handle,
    required bool video,
  }) async {
    outgoingCalls.add(uuid);
  }

  @override
  Future<void> dismissIncomingCall({required String uuid}) async {
    dismissedUuids.add(uuid);
  }

  void fireIncoming(NativeIncomingCallEvent e) => _incoming.add(e);
  void fireAudioActivated() => _activated.add(null);
  void fireAudioDeactivated() => _deactivated.add(null);
}

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  YapApp appFor(int device) {
    final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://127.0.0.1:9');
    app.debugSetDevice(device);
    return app;
  }

  // Alice (who started the call), Bob and Carol share one group, with the call session on Alice.
  Future<({int alice, int bob, int carol, Uint8List gid, Uint8List callId})> threeInGroup(String id) async {
    final gid = uuidBytes(id);
    final alice = core.deviceNew('alice/a');
    final bob = core.deviceNew('bob/b');
    final carol = core.deviceNew('carol/c');
    core.convCreate(alice, gid);
    final addBob = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
    core.convJoin(bob, addBob.welcome);
    final addCarol = core.convAddMembers(alice, gid, [core.keyPackage(carol)]);
    core.convApplyCommit(bob, gid, addCarol.commit);
    core.convJoin(carol, addCarol.welcome);
    return (alice: alice, bob: bob, carol: carol, gid: gid, callId: Uint8List.fromList(List.generate(16, (i) => 90 + i)));
  }

  CallSession sessionFor(Uint8List gid, Uint8List callId, FakeCallMedia media, {String? id}) => CallSession(
        conversationId: id ?? 'c1',
        callId: encodeCallId(callId),
        callIdBytes: callId,
        groupId: gid,
        startedByMe: true,
        media: media,
      )
        ..state = CallState.connected
        ..installedEpoch = 0
        ..sendEpoch = 0;

  group('key rotation', () {
    test('a new epoch installs the new key first, then switches the sender after the grace period', () async {
      final g = await threeInGroup('00000000-0000-4000-8000-0000000000a1');
      final app = appFor(g.alice);
      app.calls.keySwitchGrace = const Duration(milliseconds: 30);
      final media = FakeCallMedia();
      final session = sessionFor(g.gid, g.callId, media)..installedEpoch = core.convEpoch(g.alice, g.gid);
      app.calls.session = session;
      final before = core.convEpoch(g.alice, g.gid);

      // Someone joins: Alice's group advances an epoch and her app notices on its next change.
      final dave = core.deviceNew('dave/d');
      final add = core.convAddMembers(g.alice, g.gid, [core.keyPackage(dave)]);
      expect(add.commit, isNotEmpty);
      app.notifyListeners();
      await app.calls.keyQueue;

      final epoch = before + 1;
      expect(core.convEpoch(g.alice, g.gid), epoch);
      expect(media.log, ['install:${callKeyIndex(epoch)}'], reason: 'installed at once, not switched yet');
      expect(media.installed[callKeyIndex(epoch)], deriveCallKey(core, g.alice, g.gid, g.callId));

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(media.log, ['install:${callKeyIndex(epoch)}', 'use:${callKeyIndex(epoch)}']);
      expect(session.sendEpoch, epoch);
    });

    test('the key a receiver installs equals the one the sender derives for the same epoch', () async {
      final g = await threeInGroup('00000000-0000-4000-8000-0000000000a2');
      final app = appFor(g.alice);
      final media = FakeCallMedia();
      app.calls.session = sessionFor(g.gid, g.callId, media)..installedEpoch = core.convEpoch(g.alice, g.gid);
      final dave = core.deviceNew('dave/d');
      final add = core.convAddMembers(g.alice, g.gid, [core.keyPackage(dave)]);
      core.convApplyCommit(g.bob, g.gid, add.commit);
      app.notifyListeners();
      await app.calls.keyQueue;
      final bobKey = deriveCallKey(core, g.bob, g.gid, g.callId);
      expect(media.installed[callKeyIndex(core.convEpoch(g.alice, g.gid))], bobKey);
    });

    test('a device removed from the group ends the call for itself, with the reason', () async {
      final g = await threeInGroup('00000000-0000-4000-8000-0000000000a3');
      final carolApp = appFor(g.carol);
      final media = FakeCallMedia();
      final session = sessionFor(g.gid, g.callId, media)..installedEpoch = core.convEpoch(g.carol, g.gid);
      carolApp.calls.session = session;

      final removal = core.convRemoveMembersStaged(g.alice, g.gid, ['carol/']);
      core.convCommitConfirm(g.alice, g.gid);
      core.convApplyCommit(g.carol, g.gid, removal);
      carolApp.notifyListeners();
      await Future<void>.delayed(Duration.zero); // media is closed after the listener is cancelled

      expect(carolApp.calls.session, isNull);
      expect(carolApp.calls.failed, same(session));
      expect(session.failure, CallFailure.removed);
      expect(session.state, CallState.failed);
      expect(media.log, contains('close'));
      // Nothing was installed for the epoch carol cannot derive.
      expect(media.log.where((l) => l.startsWith('install')), isEmpty);
    });
  });

  group('ringing', () {
    Conversation chat({ConversationState state = ConversationState.joined}) =>
        Conversation(id: 'chat-1', peer: 'bea', state: state);

    ChatMessage ring({
      String? id,
      String e = 'start',
      bool mine = false,
      String sender = 'bea',
      Duration age = Duration.zero,
      int seq = 5,
    }) {
      final callId = id ?? encodeCallId(Uint8List.fromList(List.generate(16, (i) => i)));
      return ChatMessage(
        seq: seq,
        mine: mine,
        time: DateTime.now().subtract(age),
        text: '',
        sender: sender,
        ctl: 'call',
        data: {'id': callId, 'e': e},
      );
    }

    test('a live start from someone else rings the chat', () {
      final app = appFor(1);
      final c = chat();
      app.callsOnControl(c, ring(), live: true);
      expect(c.incomingCall, isNotNull);
      expect(c.incomingCall!.from, 'bea');
    });

    test('history never rings, and neither does a start that is a minute old, or one of mine', () {
      final app = appFor(1);
      final c = chat();
      app.callsOnControl(c, ring(), live: false);
      expect(c.incomingCall, isNull, reason: 'catching up on history');
      app.callsOnControl(c, ring(age: const Duration(seconds: 61)), live: true);
      expect(c.incomingCall, isNull, reason: 'stale');
      app.callsOnControl(c, ring(mine: true), live: true);
      expect(c.incomingCall, isNull, reason: 'my own other device');
    });

    test('a muted chat, a blocked sender, a chat that is not accepted, or a call already in progress does not ring', () {
      final app = appFor(1);
      // Muted in the synced settings (the old per-chat flag is migrated into them).
      final muted = chat();
      app.settings.chatPrefs[muted.id] = const ChatPref(muteUntil: -1);
      app.callsOnControl(muted, ring(), live: true);
      expect(muted.incomingCall, isNull);
      final blocked = chat();
      app.blockedUsernames = {'bea'};
      app.callsOnControl(blocked, ring(), live: true);
      expect(blocked.incomingCall, isNull, reason: 'a blocked person does not ring');
      app.blockedUsernames = {};
      final invited = chat(state: ConversationState.invited);
      app.callsOnControl(invited, ring(), live: true);
      expect(invited.incomingCall, isNull);
      final busy = chat();
      app.calls.session = CallSession(
        conversationId: 'other',
        callId: 'x',
        callIdBytes: Uint8List(16),
        groupId: Uint8List(16),
        startedByMe: false,
        media: FakeCallMedia(),
      );
      app.callsOnControl(busy, ring(), live: true);
      expect(busy.incomingCall, isNull);
    });

    test('any member can clear a ring and ongoing call with end; dismissing it is local', () {
      final app = appFor(1);
      final c = chat();
      app.callsOnControl(c, ring(), live: true);
      expect(app.ongoingCallFor(c.id)?.callId, ring().data!['id']);
      app.callsOnControl(c, ring(e: 'end', sender: 'carl'), live: true);
      expect(c.incomingCall, isNull);
      expect(app.ongoingCallFor(c.id), isNull);

      app.callsOnControl(c, ring(), live: true);
      app.callsOnControl(c, ring(e: 'end'), live: true);
      expect(c.incomingCall, isNull);
      expect(app.ongoingCallFor(c.id), isNull);

      app.callsOnControl(c, ring(), live: true);
      app.dismissIncomingCall(c);
      expect(c.incomingCall, isNull);
    });

    test('a hello names a device for the call; a malformed one names nothing', () {
      final app = appFor(1);
      final c = chat();
      final id = encodeCallId(Uint8List.fromList(List.generate(16, (i) => i)));
      app.callsOnControl(c, ring(e: 'hello'), live: true);
      expect(app.callNameFor(id, 'dev-1'), isNull);
      app.callsOnControl(
        c,
        ChatMessage(seq: 9, mine: false, time: DateTime.now(), text: '', sender: 'bea', ctl: 'call', data: {'id': id, 'e': 'hello', 'dev': 'dev-1'}),
        live: true,
      );
      expect(app.callNameFor(id, 'dev-1'), 'bea');
      expect(app.callNameFor(id, 'unknown'), isNull);
      // Malformed call ids are ignored entirely.
      app.callsOnControl(
        c,
        ChatMessage(seq: 10, mine: false, time: DateTime.now(), text: '', sender: 'bea', ctl: 'call', data: {'id': 'bad', 'e': 'hello', 'dev': 'x'}),
        live: true,
      );
      expect(app.callNameFor('bad', 'x'), isNull);
    });
  });

  group('ongoing call', () {
    final id = encodeCallId(Uint8List.fromList(List.generate(16, (i) => 50 + i)));

    Conversation chat() =>
        Conversation(id: 'chat-1', peer: 'bea', state: ConversationState.joined);

    ChatMessage control(String e, {String sender = 'bea', bool mine = false, Map<String, dynamic>? extra}) =>
        ChatMessage(
          seq: 9,
          mine: mine,
          time: DateTime.now(),
          text: '',
          sender: sender,
          ctl: 'call',
          data: {'id': id, 'e': e, ...?extra},
        );

    test('start marks an ongoing call even while this device is in a call; end clears it', () {
      final app = appFor(1);
      final c = chat();
      app.calls.session = CallSession(
        conversationId: 'other',
        callId: 'x',
        callIdBytes: Uint8List(16),
        groupId: Uint8List(16),
        startedByMe: false,
        media: FakeCallMedia(),
      );
      app.callsOnControl(c, control('start'), live: true);
      expect(app.ongoingCallFor(c.id)?.callId, id);
      expect(c.incomingCall, isNull, reason: 'busy in another call, so no ring');

      app.callsOnControl(c, control('end', sender: 'mallory'), live: true);
      expect(app.ongoingCallFor(c.id), isNull);
    });

    test('another member end clears the ring and ongoing call after the starter left with leave', () {
      final app = appFor(1);
      final c = chat();
      app.callsOnControl(c, control('start', sender: 'bea'), live: true);
      app.callsOnControl(c, control('hello', sender: 'bea', extra: {'dev': 'dev-bea'}), live: true);
      expect(app.ongoingCallFor(c.id)?.callId, id);
      expect(c.incomingCall?.callId, id);
      expect(app.calls.namesByCall[id], isNotNull);

      // The starter leaves while another member remains: the call and ring stay.
      app.callsOnControl(c, control('leave', sender: 'bea', extra: {'dev': 'dev-bea'}), live: true);
      expect(app.ongoingCallFor(c.id)?.callId, id);
      expect(c.incomingCall?.callId, id);
      expect(app.calls.namesByCall[id], isNotNull);

      // The last remaining member ends it; end is valid from anyone authenticated.
      app.callsOnControl(c, control('end', sender: 'carl'), live: true);
      expect(app.ongoingCallFor(c.id), isNull);
      expect(c.incomingCall, isNull);
      expect(app.calls.namesByCall[id], isNull);
    });

    test('a device leaving keeps the ongoing call and only removes that device name', () {
      final app = appFor(1);
      final c = chat();
      app.callsOnControl(c, control('start'), live: true);
      app.callsOnControl(c, control('hello', extra: {'dev': 'dev-bob'}), live: true);
      expect(app.callNameFor(id, 'dev-bob'), 'bea');

      app.callsOnControl(c, control('leave', extra: {'dev': 'dev-bob'}), live: true);
      expect(app.ongoingCallFor(c.id)?.callId, id, reason: 'others may still be in the room');
      expect(app.callNameFor(id, 'dev-bob'), isNull);
      expect(app.calls.namesByCall[id], isNotNull);
    });
  });

  group('CallKit audio races, cancelCall on failed connect, and native dismissal', () {
    test('onAudioSessionDeactivated does not mute LiveKit once callKitModeActive is false', () async {
      final app = appFor(1);
      final bridge = _FakeNativeCallBridge();
      app.calls.nativeBridge = bridge;
      final audioEvents = <bool>[];
      LiveKitCallMedia.debugOnExternalAudioActive = audioEvents.add;
      addTearDown(() {
        LiveKitCallMedia.debugOnExternalAudioActive = null;
        app.dispose();
      });

      await app.initNativeCalls();

      // While callKitModeActive is true, activation & deactivation both forward.
      app.calls.callKitModeActive = true;
      bridge.fireAudioActivated();
      await Future<void>.delayed(Duration.zero);
      expect(app.calls.nativeAudioActivated, isTrue);
      expect(audioEvents, [true]);

      bridge.fireAudioDeactivated();
      await Future<void>.delayed(Duration.zero);
      expect(app.calls.nativeAudioActivated, isFalse);
      expect(audioEvents, [true, false]);

      // After CallKit mode ends, late didDeactivate must NOT mute LiveKit again.
      audioEvents.clear();
      app.calls.callKitModeActive = false;
      bridge.fireAudioDeactivated();
      await Future<void>.delayed(Duration.zero);
      expect(app.calls.nativeAudioActivated, isFalse);
      expect(audioEvents, isEmpty);
    });

    test('onAudioSessionActivated retries enabling mic when call was connected without mic', () async {
      final app = appFor(1);
      final bridge = _FakeNativeCallBridge();
      app.calls.nativeBridge = bridge;
      addTearDown(app.dispose);
      await app.initNativeCalls();

      final media = FakeCallMedia();
      final session = CallSession(
        conversationId: 'c1',
        callId: encodeCallId(Uint8List(16)),
        callIdBytes: Uint8List(16),
        groupId: Uint8List(16),
        startedByMe: false,
        media: media,
      )
        ..state = CallState.connected
        ..mic = false;
      app.calls.session = session;
      app.settings.callsStartWithMic = true;

      bridge.fireAudioActivated();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(session.mic, isTrue);
      expect(media.log, contains('mic:true'));
    });

    test('joinCall fires cancelCall when startedByMe and media.connect throws', () async {
      const convId = '00000000-0000-4000-8000-0000000000c9';
      final gid = uuidBytes(convId);
      final dev = core.deviceNew('alice/fail-connect');
      core.convCreate(dev, gid);
      final app = appFor(dev);
      addTearDown(() {
        app.dispose();
        core.deviceFree(dev);
      });

      final cancelled = <String>[];
      app.api = ApiClient(
        'https://yap.test',
        client: MockClient((req) async {
          if (req.url.path.endsWith('/call')) {
            return http.Response(jsonEncode({'token': 'tok', 'url': '/'}), 200);
          }
          if (req.url.path.endsWith('/call/cancel')) {
            cancelled.add((jsonDecode(req.body) as Map)['call_id'] as String);
            return http.Response('', 204);
          }
          return http.Response('', 204);
        }),
      );
      app.calls.enabled = true;
      app.calls.mediaFactory = () => FakeCallMedia()..failConnect = true;
      final c = Conversation(id: convId, peer: 'bea', state: ConversationState.joined);
      app.debugAddConversation(c);

      final callId = encodeCallId(Uint8List.fromList(List.generate(16, (i) => i + 1)));
      await expectLater(
        () => app.joinCall(c, callId, video: true, startedByMe: true),
        throwsA(isA<ApiException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(cancelled, [callId]);
      expect(app.activeCall, isNull);
    });

    test('native incoming call from blocked peer is dismissed and control end dismisses by callId', () async {
      final app = appFor(1);
      final bridge = _FakeNativeCallBridge();
      app.calls.nativeBridge = bridge;
      app.phase = Phase.signedIn;
      addTearDown(app.dispose);
      await app.initNativeCalls();

      final c = Conversation(id: 'chat-blk', peer: 'mallory', state: ConversationState.joined);
      app.debugAddConversation(c);
      app.blockedUsernames = {'mallory'};

      final callId = encodeCallId(Uint8List.fromList(List.generate(16, (i) => i + 3)));
      bridge.fireIncoming(
        NativeIncomingCallEvent(
          uuid: 'native-uuid-1',
          convId: c.id,
          callId: callId,
          caller: '',
          video: false,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(c.incomingCall, isNull);
      expect(bridge.dismissedUuids, ['native-uuid-1']);

      // Control `end` dismisses by callId even when no local incomingCall.nativeUuid existed.
      bridge.dismissedUuids.clear();
      app.callsOnControl(
        c,
        ChatMessage(
          seq: 12,
          mine: false,
          time: DateTime.now(),
          text: '',
          sender: 'mallory',
          ctl: 'call',
          data: {'id': callId, 'e': 'end'},
        ),
        live: true,
      );
      expect(bridge.dismissedUuids, [callId]);
    });
  });
}
