// Active-call discovery: the API call, the state cache and its failure rule, starting a call
// when one is already running in the chat, and leaving without ending the call for the others.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/calls/call_keys.dart';
import 'package:yappitron/src/calls/call_media.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/call_session.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/strings/calls.dart';

import 'calls_fakes.dart';

class _Posted {
  _Posted(this.conversationId, this.data);
  final String conversationId;
  final Uint8List data;
}

class _FakeCallApi implements ApiClient {
  String? active;
  bool activeFails = false;
  int activeStatus = 502;
  String activeError = 'calls service unavailable';
  int activeCalls = 0;
  bool deferActive = false;
  final List<Completer<String?>> pendingActive = [];
  bool callsConfigFails = false;
  int callsConfigCalls = 0;
  Completer<Map<String, dynamic>>? callsConfigGate;
  bool postMessageThrows = false;
  Completer<({String token, String url})>? tokenGate;
  Object? tokenError;
  final List<String> tokens = [];
  final List<_Posted> posted = [];
  int _seq = 0;
  int? failTokenStatus;

  @override
  Uri get base => Uri.parse('https://yap.test');

  @override
  String? token;

  @override
  Future<String?> callActive(String conversationId) async {
    activeCalls++;
    if (activeFails) throw ApiException(activeStatus, activeError);
    if (deferActive) {
      final c = Completer<String?>();
      pendingActive.add(c);
      return c.future;
    }
    return active;
  }

  @override
  Future<Map<String, dynamic>> callsConfig() async {
    callsConfigCalls++;
    if (callsConfigGate case final gate?) return gate.future;
    if (callsConfigFails) throw ApiException(0, 'offline');
    return {'enabled': true, 'max_participants': 10};
  }

  final List<String> cancelledCalls = [];

  @override
  Future<({String token, String url})> callToken(String conversationId, String callId, {bool video = false}) async {
    if (tokenError case final error?) throw error;
    if (tokenGate case final gate?) {
      final t = await gate.future;
      tokens.add(callId);
      return t;
    }
    if (failTokenStatus case final status?) throw ApiException(status, 'token refused');
    tokens.add(callId);
    return (token: 'fake-token', url: '/');
  }

  @override
  Future<void> cancelCall(String conversationId, String callId) async {
    cancelledCalls.add(callId);
  }

  @override
  Future<int> postMessage(String id, int kind, Uint8List data, {bool notify = false, int? baseSeq}) async {
    if (postMessageThrows) throw StateError('post failed');
    posted.add(_Posted(id, data));
    return ++_seq;
  }

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _GatedCallMedia extends FakeCallMedia {
  final Completer<void> connectGate = Completer<void>();
  bool connectStarted = false;

  @override
  Future<void> connect({
    required Uri url,
    required String token,
    required Uint8List key,
    required int keyIndex,
    bool initialSpeaker = false,
  }) async {
    connectStarted = true;
    await connectGate.future;
    return super.connect(
      url: url,
      token: token,
      key: key,
      keyIndex: keyIndex,
      initialSpeaker: initialSpeaker,
    );
  }
}

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  group('ApiClient.callActive', () {
    test('returns the call id, returns null for no call, and throws the server message on 502', () async {
      final api = ApiClient(
        'https://yap.test',
        client: MockClient((r) async {
          expect(r.method, 'GET');
          switch (r.url.path) {
            case '/api/v1/conversations/c1/call/active':
              return http.Response(jsonEncode({'call_id': 'call-1'}), 200);
            case '/api/v1/conversations/c2/call/active':
              return http.Response(jsonEncode({'call_id': null}), 200);
            case '/api/v1/conversations/c3/call/active':
              return http.Response(jsonEncode({'error': 'calls service unavailable'}), 502);
            default:
              return http.Response('{"error":"not found"}', 404);
          }
        }),
      );
      expect(await api.callActive('c1'), 'call-1');
      expect(await api.callActive('c2'), isNull);
      await expectLater(
        api.callActive('c3'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.status, 'status', 502)
              .having((e) => e.message, 'message', 'calls service unavailable'),
        ),
      );
    });
  });

  group('active call state', () {
    final callA = encodeCallId(Uint8List.fromList(List.generate(16, (i) => 40 + i)));
    final callB = encodeCallId(Uint8List.fromList(List.generate(16, (i) => 80 + i)));

    ({YapApp app, _FakeCallApi api, int alice, int bob, Uint8List gid, String chatId, FakeCallMedia Function() media})
        harness(String gidText, String label) {
      final gid = uuidBytes(gidText);
      final chatId = gidText;
      final alice = core.deviceNew('alice/$label');
      final bob = core.deviceNew('bob/$label');
      core.convCreate(alice, gid);
      final add = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
      core.convJoin(bob, add.welcome);

      final api = _FakeCallApi();
      final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'https://yap.test');
      app.api = api;
      app.username = 'alice';
      app.debugSetDevice(alice);
      app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 7)));
      app.debugAddConversation(Conversation(id: chatId, peer: 'bob', state: ConversationState.joined));
      app.calls.enabled = true;
      FakeCallMedia? last;
      app.calls.mediaFactory = () => last = FakeCallMedia();
      FakeCallMedia media() => last!;
      return (app: app, api: api, alice: alice, bob: bob, gid: gid, chatId: chatId, media: media);
    }

    List<Map<String, dynamic>> controlsOf(_FakeCallApi api, int bob, Uint8List gid, {int from = 0}) => [
      for (final p in api.posted.skip(from))
        (jsonDecode(utf8.decode(core.convDecrypt(bob, gid, p.data).plaintext)) as Map)
            .cast<String, dynamic>(),
    ];

    test('refreshActiveCall updates ongoingByChat, throttles, clears on null, and keeps a known call on failure', () async {
      final h = harness('00000000-0000-4000-8000-0000000000c3', 'refresh');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      var now = DateTime(2026, 12, 24, 12);
      app.clock = () => now;
      var notified = 0;
      app.addListener(() => notified++);

      api.active = callA;
      await app.refreshActiveCall(chatId);
      expect(app.ongoingCallFor(chatId)?.callId, callA);
      expect(api.activeCalls, 1);
      expect(notified, greaterThan(0));

      // Inside the cache window no request is sent.
      await app.refreshActiveCall(chatId);
      expect(api.activeCalls, 1);

      now = now.add(const Duration(seconds: 6));
      api.active = null;
      await app.refreshActiveCall(chatId);
      expect(app.ongoingCallFor(chatId), isNull);
      expect(api.activeCalls, 2);

      api.active = callB;
      await app.refreshActiveCall(chatId, force: true);
      expect(app.ongoingCallFor(chatId)?.callId, callB);
      expect(app.calls.activeCallLookupFailed, isEmpty);

      // A failed lookup marks the chat failed and never clears the known call.
      api.activeFails = true;
      await app.refreshActiveCall(chatId, force: true);
      expect(app.calls.activeCallLookupFailed, contains(chatId));
      expect(app.ongoingCallFor(chatId)?.callId, callB);

      api.activeFails = false;
      await app.refreshActiveCall(chatId, force: true);
      expect(app.calls.activeCallLookupFailed, isEmpty);
      expect(app.ongoingCallFor(chatId)?.callId, callB);
      app.dispose();
    });

    test('startCall joins the active call the server reports and never creates a new room', () async {
      final h = harness('00000000-0000-4000-8000-0000000000c4', 'join-active');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      api.active = callA;
      final chat = app.conversation(chatId)!;

      await app.startCall(chat, video: true);

      expect(api.activeCalls, 1, reason: 'checked the server before creating a call');
      expect(api.tokens, [callA], reason: 'asked for a token for the existing call id');
      expect(app.activeCall?.callId, callA);
      expect(app.activeCall?.startedByMe, isFalse, reason: 'this device joined, it did not start');
      expect(api.posted, isEmpty, reason: 'no start ring and no new call');
      expect(h.media().log, contains('camera:true'));
      expect(app.ongoingCallFor(chatId)?.callId, callA);
      app.dispose();
    });

    test('startCall refuses to create a room when the active-call lookup fails', () async {
      final h = harness('00000000-0000-4000-8000-0000000000c5', 'lookup-fail');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      api.activeFails = true;
      final chat = app.conversation(chatId)!;

      await expectLater(
        app.startCall(chat, video: false),
        throwsA(
          isA<ApiException>()
              .having((e) => e.message, 'message', CallText.errCheckCall)
              .having((e) => e.status, 'status', 0),
        ),
      );
      expect(app.activeCall, isNull);
      expect(api.tokens, isEmpty, reason: 'never asked for a token for a new room');
      expect(api.posted, isEmpty);
      expect(app.calls.activeCallLookupFailed, contains(chatId));
      app.dispose();
    });

    test('startCall rechecks a cached ongoing call: a null result starts a new call', () async {
      final h = harness('00000000-0000-4000-8000-0000000000c8', 'cached-ended');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      app.calls.ongoingByChat[chatId] = OngoingCall(
        callId: callA,
        updatedAt: DateTime.now(),
      );
      api.active = null;

      await app.startCall(chat, video: false);

      expect(api.activeCalls, 1, reason: 'the cached call was rechecked');
      expect(api.tokens, hasLength(1));
      final created = api.tokens.single;
      expect(created, isNot(callA));
      expect(app.activeCall?.callId, created);
      expect(app.ongoingCallFor(chatId)?.callId, created);
      final start = controlsOf(api, h.bob, h.gid).firstWhere((c) => c['ctl'] == 'call');
      expect((start['cd'] as Map)['id'], created);
      app.dispose();
    });

    test('startCall joins the server id even when a different cached call id exists', () async {
      final h = harness('00000000-0000-4000-8000-0000000000c9', 'cached-other');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      app.calls.ongoingByChat[chatId] = OngoingCall(
        callId: callA,
        updatedAt: DateTime.now(),
      );
      api.active = callB;

      await app.startCall(chat, video: false);

      expect(api.activeCalls, 1);
      expect(api.tokens, [callB]);
      expect(app.activeCall?.callId, callB);
      expect(app.ongoingCallFor(chatId)?.callId, callB);
      expect(api.posted, isEmpty);
      app.dispose();
    });

    test('startCall refuses when the lookup fails even with a cached ongoing call', () async {
      final h = harness('00000000-0000-4000-8000-0000000000ca', 'cached-fail');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      app.calls.ongoingByChat[chatId] = OngoingCall(
        callId: callA,
        updatedAt: DateTime.now(),
      );
      api.activeFails = true;

      await expectLater(
        app.startCall(chat, video: false),
        throwsA(
          isA<ApiException>()
              .having((e) => e.message, 'message', CallText.errCheckCall)
              .having((e) => e.status, 'status', 0),
        ),
      );
      expect(app.activeCall, isNull);
      expect(api.tokens, isEmpty);
      expect(api.posted, isEmpty);
      expect(app.calls.activeCallLookupFailed, contains(chatId));
      expect(app.ongoingCallFor(chatId)?.callId, callA, reason: 'cached call stays for the UI');
      app.dispose();
    });

    test('startCall creates and rings a new call when the server says there is no active one', () async {
      final h = harness('00000000-0000-4000-8000-0000000000c6', 'start-new');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      api.active = null;
      final chat = app.conversation(chatId)!;

      await app.startCall(chat, video: false);

      expect(api.activeCalls, 1);
      expect(api.tokens, hasLength(1));
      final created = api.tokens.single;
      expect(app.activeCall?.callId, created);
      expect(app.activeCall?.startedByMe, isTrue);
      expect(app.ongoingCallFor(chatId)?.callId, created);
      final controls = controlsOf(api, h.bob, h.gid);
      final start = controls.firstWhere((c) => c['ctl'] == 'call');
      expect((start['cd'] as Map)['id'], created);
      expect((start['cd'] as Map)['e'], 'start');
      app.dispose();
    });

    test('leaving while a remote peer remains sends leave, keeps the ongoing call, and rejoining uses the same call id',
        () async {
      final h = harness('00000000-0000-4000-8000-0000000000c7', 'leave-rejoin');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      api.active = callA;

      await app.joinCall(chat, callA, video: false);
      final first = h.media();
      first.peerList = [
        CallPeer(identity: 'local-dev', isLocal: true),
        CallPeer(identity: 'remote-dev', isLocal: false, micOn: true),
      ];
      app.calls.namesByCall[callA] = {'remote-dev': 'bob'};

      await app.leaveCall();

      expect(app.activeCall, isNull);
      expect(app.ongoingCallFor(chatId)?.callId, callA, reason: 'someone is still in the room');
      expect(app.calls.namesByCall[callA]?['remote-dev'], 'bob');
      var controls = controlsOf(api, h.bob, h.gid);
      expect(controls, hasLength(1));
      expect((controls.single['cd'] as Map)['e'], 'leave');
      expect((controls.single['cd'] as Map)['id'], callA);

      // The ongoing call stays joinable with the same id, without starting a new room.
      await app.startCall(chat, video: false);
      expect(app.activeCall?.callId, callA);
      expect(api.tokens, [callA, callA]);
      expect(api.posted, hasLength(1), reason: 'no second start ring');

      // When the last peer leaves, the call ends and is forgotten.
      api.active = null;
      final second = h.media();
      second.peerList = [CallPeer(identity: 'local-dev', isLocal: true)];
      await app.leaveCall();
      expect(app.ongoingCallFor(chatId), isNull);
      expect(app.calls.namesByCall[callA], isNull);
      final ended = controlsOf(api, h.bob, h.gid, from: 1);
      expect(ended, hasLength(1));
      expect((ended.single['cd'] as Map)['e'], 'end');
      app.dispose();
    });

    test('refreshActiveCall ignores an older out-of-order response', () async {
      final h = harness('00000000-0000-4000-8000-0000000000cb', 'out-of-order');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      api.deferActive = true;

      final first = app.refreshActiveCall(chatId, force: true);
      final second = app.refreshActiveCall(chatId, force: true);
      expect(api.pendingActive, hasLength(2));

      api.pendingActive[1].complete(callB);
      await second;
      expect(app.ongoingCallFor(chatId)?.callId, callB);

      api.pendingActive[0].completeError(ApiException(502, 'old failure'));
      await first;
      expect(app.ongoingCallFor(chatId)?.callId, callB);
      expect(app.calls.activeCallLookupFailed, isEmpty);
      app.dispose();
    });

    test('loadCallsConfig retries after an offline failure with backoff and an in-flight guard', () async {
      final api = _FakeCallApi();
      final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'https://yap.test');
      app.api = api;
      var now = DateTime(2026, 12, 24, 12);
      app.clock = () => now;
      api.callsConfigFails = true;

      await app.loadCallsConfig();
      expect(api.callsConfigCalls, 1);
      expect(app.calls.enabled, isNull);
      expect(app.calls.callsConfigFailures, 1);

      await app.loadCallsConfig();
      expect(api.callsConfigCalls, 1, reason: 'backoff skips an immediate retry');

      now = now.add(const Duration(seconds: 2));
      api.callsConfigFails = false;
      await app.loadCallsConfig();
      expect(api.callsConfigCalls, 2);
      expect(app.calls.enabled, isTrue);
      expect(app.calls.callsConfigFailures, 0);

      final api2 = _FakeCallApi();
      final gate = Completer<Map<String, dynamic>>();
      api2.callsConfigGate = gate;
      final app2 = YapApp(core: core, store: MemoryStore(), serverUrl: 'https://yap.test');
      app2.api = api2;
      final a = app2.loadCallsConfig();
      final b = app2.loadCallsConfig();
      expect(api2.callsConfigCalls, 1, reason: 'in-flight guard');
      gate.complete({'enabled': true, 'max_participants': 10});
      await Future.wait([a, b]);
      expect(api2.callsConfigCalls, 1);
      expect(app2.calls.enabled, isTrue);
      app.dispose();
      app2.dispose();
    });

    test('joinCall abandoned while waiting for the token closes media and mutates nothing', () async {
      final h = harness('00000000-0000-4000-8000-0000000000cc', 'join-token-race');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      final gate = Completer<({String token, String url})>();
      api.tokenGate = gate;

      final join = app.joinCall(chat, callA, video: false);
      expect(app.activeCall, isNotNull);
      final media = h.media();
      await app.leaveCall();
      gate.complete((token: 'late-token', url: '/'));
      await join;

      expect(app.activeCall, isNull);
      expect(app.ongoingCallFor(chatId), isNull);
      expect(app.calls.namesByCall[callA], isNull);
      expect(media.log.where((l) => l.startsWith('connect:')), isEmpty);
      expect(media.log, contains('close'));
      app.dispose();
    });

    test('joinCall abandoned while connecting closes media and never becomes connected', () async {
      final h = harness('00000000-0000-4000-8000-0000000000cd', 'join-connect-race');
      final app = h.app;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      final media = _GatedCallMedia();
      app.calls.mediaFactory = () => media;

      final join = app.joinCall(chat, callA, video: false);
      await Future<void>.delayed(Duration.zero);
      expect(media.connectStarted, isTrue);
      final session = app.activeCall!;
      final leave = app.leaveCall();
      expect(app.activeCall, isNull);
      media.connectGate.complete();
      await join;
      await leave;

      expect(session.state, isNot(CallState.connected));
      expect(app.activeCall, isNull);
      expect(app.ongoingCallFor(chatId), isNull);
      expect(app.calls.namesByCall[callA], isNull);
      expect(media.log, contains('close'));
      expect(media.log.where((l) => l.startsWith('mic:')), isEmpty);
      app.dispose();
    });

    test('joinCall rolls back token and media setup errors without leaking', () async {
      final h = harness('00000000-0000-4000-8000-0000000000ce', 'join-token-error');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      api.tokenError = StateError('broken token route');

      await expectLater(
        app.joinCall(chat, callA, video: false),
        throwsA(isA<ApiException>()),
      );
      final media = h.media();
      expect(app.activeCall, isNull);
      expect(media.log, contains('close'));
      expect(app.ongoingCallFor(chatId), isNull);
      expect(app.calls.namesByCall[callA], isNull);
      app.dispose();
    });

    test('joinCall rolls back a media connect error and disposes media', () async {
      final h = harness('00000000-0000-4000-8000-0000000000d2', 'join-connect-error');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      final media = FakeCallMedia()..failConnect = true;
      app.calls.mediaFactory = () => media;

      await expectLater(
        app.joinCall(chat, callA, video: false),
        throwsA(
          isA<ApiException>().having((e) => e.message, 'message', CallText.errConnect),
        ),
      );
      expect(app.activeCall, isNull);
      expect(app.calls.failed?.failure, CallFailure.connect);
      expect(media.log, contains('close'));
      expect(app.ongoingCallFor(chatId), isNull);
      expect(app.calls.namesByCall[callA], isNull);
      expect(api.posted.where((p) => p.conversationId == chatId), isEmpty);
      app.dispose();
    });

    test('leaveCall closes the UI before the control send and still disposes if sending throws', () async {
      final h = harness('00000000-0000-4000-8000-0000000000cf', 'leave-race');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      await app.joinCall(chat, callA, video: false);
      final media = h.media();
      api.postMessageThrows = true;
      var notified = 0;
      app.addListener(() => notified++);

      final leaving = app.leaveCall();
      expect(app.activeCall, isNull);
      expect(notified, greaterThan(0));
      await leaving;
      expect(media.log, contains('close'));
      expect(app.ongoingCallFor(chatId), isNull);
      app.dispose();
    });

    test('media toggles clear notices and serialise rapid double taps', () async {
      final h = harness('00000000-0000-4000-8000-0000000000d0', 'toggles');
      final app = h.app;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      await app.joinCall(chat, callA, video: false);
      final session = app.activeCall!;
      final media = h.media();

      session.notice = CallFailure.unknown;
      await app.toggleCamera();
      expect(session.camera, isTrue);
      expect(session.notice, isNull);

      session.notice = CallFailure.unknown;
      await app.toggleScreenShare();
      expect(session.screen, isTrue);
      expect(session.notice, isNull);

      final micBefore = session.mic;
      final micStart = media.log.length;
      await Future.wait([app.toggleMic(), app.toggleMic()]);
      expect(session.mic, micBefore, reason: 'two toggles return to the starting state');
      expect(
        media.log.skip(micStart).where((l) => l.startsWith('mic:')).toList(),
        ['mic:${!micBefore}', 'mic:$micBefore'],
      );

      final cameraBefore = session.camera;
      final cameraStart = media.log.length;
      await Future.wait([app.toggleCamera(), app.toggleCamera()]);
      expect(session.camera, cameraBefore);
      expect(
        media.log.skip(cameraStart).where((l) => l.startsWith('camera:')).toList(),
        ['camera:${!cameraBefore}', 'camera:$cameraBefore'],
      );
      app.dispose();
    });

    test('dispose clears ring timers and closes active call media', () async {
      final h = harness('00000000-0000-4000-8000-0000000000d1', 'dispose');
      final app = h.app;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      app.callsOnControl(
        chat,
        ChatMessage(
          seq: 1,
          mine: false,
          time: DateTime.now(),
          text: '',
          sender: 'bob',
          ctl: 'call',
          data: {'id': callB, 'e': 'start'},
        ),
        live: true,
      );
      expect(app.calls.ringTimers, isNotEmpty);
      await app.joinCall(chat, callA, video: false);
      final media = h.media();
      app.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 1));
      expect(app.calls.ringTimers, isEmpty);
      expect(media.log, contains('close'));
    });

    test('leaving while a peer remains survives a transient null ListRooms answer during grace', () async {
      final h = harness('00000000-0000-4000-8000-0000000000d9', 'leave-grace');
      final app = h.app;
      final api = h.api;
      final chatId = h.chatId;
      final chat = app.conversation(chatId)!;
      var now = DateTime(2026, 12, 26, 12, 0, 0);
      app.clock = () => now;
      api.active = null; // Simulates LiveKit ListRooms stats lag right after room start.

      await app.joinCall(chat, callA, video: false);
      h.media().peerList = [
        CallPeer(identity: 'local-dev', isLocal: true),
        CallPeer(identity: 'remote-dev', isLocal: false, micOn: true),
      ];

      await app.leaveCall();
      expect(
        app.ongoingCallFor(chatId)?.callId,
        callA,
        reason: 'transient null lookup right after leaving must not hide Join call',
      );

      // Once the grace window expires, a null answer clears the call.
      now = now.add(const Duration(seconds: 9));
      await app.refreshActiveCall(chatId, force: true);
      expect(app.ongoingCallFor(chatId), isNull);
      app.dispose();
    });
  });
}
