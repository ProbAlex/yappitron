// Call media notifications: bursts of media events coalesce into one app notification, and an
// unchanged media snapshot does not notify at all. Run with:
//   flutter test test/call_media_notify_test.dart
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/calls/call_media.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';

import 'calls_fakes.dart';

/// A fake media layer whose change stream is synchronous, so a test can queue several distinct
/// snapshots before the coalesced notification microtask runs.
class _SyncCallMedia extends FakeCallMedia {
  final _sync = StreamController<void>.broadcast(sync: true);
  Future<void>? _closing;

  @override
  Stream<void> get changes => _sync.stream;

  @override
  void emit() => _sync.add(null);

  @override
  Future<void> close() => _closing ??= _closeOnce();

  Future<void> _closeOnce() async {
    await _sync.close();
    await super.close();
  }
}

class _CallApi implements ApiClient {
  int _seq = 0;

  @override
  Uri get base => Uri.parse('https://yap.test');

  @override
  String? token;

  @override
  Future<({String token, String url})> callToken(String conversationId, String callId, {bool video = false}) async =>
      (token: 'fake-token', url: '/');

  @override
  Future<void> cancelCall(String conversationId, String callId) async {}

  @override
  Future<int> postMessage(String id, int kind, Uint8List data, {bool notify = false, int? baseSeq}) async => ++_seq;

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  Future<({YapApp app, _SyncCallMedia media, Conversation chat})> joinCall() async {
    final alice = core.deviceNew('notify/alice');
    final bob = core.deviceNew('notify/bob');
    addTearDown(() {
      core.deviceFree(alice);
      core.deviceFree(bob);
    });
    final convId = newUuid();
    final gid = uuidBytes(convId);
    core.convCreate(alice, gid);
    final added = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
    core.convJoin(bob, added.welcome);
    final media = _SyncCallMedia();
    final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'https://yap.test');
    app.api = _CallApi();
    app.debugSetDevice(alice);
    app.calls.enabled = true;
    app.calls.mediaFactory = () => media;
    final chat = Conversation(id: convId, peer: 'bob', state: ConversationState.joined);
    app.debugAddConversation(chat);
    await app.joinCall(chat, 'AAAAAAAAAAAAAAAAAAAAAA', video: false);
    addTearDown(() {
      app.dispose();
      return media.close();
    });
    return (app: app, media: media, chat: chat);
  }

  test('a burst of media changes is coalesced into one app notification', () async {
    final h = await joinCall();
    var notifications = 0;
    h.app.addListener(() => notifications++);

    h.media.peerList = [CallPeer(identity: 'me-device', isLocal: true, micOn: false)];
    h.media.emit();
    h.media.peerList = [CallPeer(identity: 'me-device', isLocal: true, micOn: true)];
    h.media.emit();
    h.media.peerList = [
      CallPeer(identity: 'me-device', isLocal: true, micOn: true, speaking: true),
    ];
    h.media.emit();

    expect(notifications, 0, reason: 'the burst waits for one microtask');
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 1, reason: 'three distinct snapshots produced one rebuild');
  });

  test('identical media snapshots cause no app notification', () async {
    final h = await joinCall();
    h.media.peerList = [
      CallPeer(identity: 'me-device', isLocal: true, micOn: true, speaking: true),
    ];
    h.media.emit();
    await Future<void>.delayed(Duration.zero);

    var notifications = 0;
    h.app.addListener(() => notifications++);
    h.media.emit();
    h.media.peerList = [
      CallPeer(identity: 'me-device', isLocal: true, micOn: true, speaking: true),
    ];
    h.media.emit();
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 0);
  });
}
