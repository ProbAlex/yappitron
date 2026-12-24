// Push state with a fake platform registrar and a mocked HTTP server: the subscription body,
// mute uploads (debounced), the expiry timer, sign-in registration, disabling, sign-out, and the
// show-sender re-send. Runs against the real core (see chat_actions_test.dart).

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/push/push_base.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/settings.dart';

class FakeRegistrar implements PushRegistrar {
  FakeRegistrar({this.granted = true});
  bool granted;
  bool isSupported = true;
  int unsubscribed = 0;
  final _opens = StreamController<String>();
  final _refresh = StreamController<PushRegistration>.broadcast();

  @override
  bool get supported => isSupported;

  @override
  Future<PushPermission> permission() async => granted ? PushPermission.granted : PushPermission.denied;

  @override
  Future<PushRegistration?> subscribe(PushConfig cfg) async =>
      granted ? const WebPushRegistration(endpoint: 'https://push.example/abc', p256dh: 'PK', auth: 'AU') : null;

  @override
  Future<void> unsubscribe() async => unsubscribed++;

  @override
  Stream<String> get onOpenChat => _opens.stream;

  @override
  Stream<PushRegistration> get onRefresh => _refresh.stream;

  void openChat(String id) => _opens.add(id);
}

typedef Sent = ({String method, String path, Object? body});

late YapCore core;

Future<(YapApp, List<Sent>, FakeRegistrar)> makeApp({bool granted = true}) async {
  final sent = <Sent>[];
  final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://push.test');
  app.api = ApiClient(
    'http://push.test',
    client: MockClient((req) async {
      final body = req.body.isEmpty ? null : jsonDecode(req.body);
      sent.add((method: req.method, path: req.url.path, body: body));
      if (req.url.path == '/api/v1/push/config') {
        return http.Response(
          jsonEncode({
            'web': {'vapid_public': 'AQ'},
            'fcm': true, // VM tests take the native branch (kIsWeb is false)
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('', 204);
    }),
  );
  final registrar = FakeRegistrar(granted: granted);
  app.push.registrar = registrar;
  await app.debugActAs('alice');
  // Starts the listeners (mutes, show sender, taps) as a real sign-in does.
  await app.pushOnSignedIn();
  return (app, sent, registrar);
}

List<Sent> puts(List<Sent> sent, String path) => sent.where((s) => s.method == 'PUT' && s.path == path).toList();

Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  test('PushServerConfig reads the server answer', () {
    expect(
      PushServerConfig.fromJson({
        'web': {'vapid_public': 'AQ'},
        'fcm': false,
      }).webVapid,
      'AQ',
    );
    expect(PushServerConfig.fromJson({'web': null, 'fcm': true}).webVapid, isNull);
    expect(PushServerConfig.fromJson({'web': null, 'fcm': true}).fcm, isTrue);
  });

  test('enabling sends the subscription with keys, show_sender and the mute map', () async {
    final (app, sent, _) = await makeApp();
    await app.updateSettings((s) => s.chatPrefs['c1'] = const ChatPref(muteUntil: -1));
    sent.clear();

    expect(await app.enablePush(), PushResult.on);

    final body = puts(sent, '/api/v1/push/subscription').single.body as Map;
    expect(body, {
      'kind': 'web',
      'endpoint': 'https://push.example/abc',
      'p256dh': 'PK',
      'auth': 'AU',
      'show_sender': false,
      'muted': {'c1': -1},
    });
    expect(app.device.pushOnHere, isTrue);
    expect(app.settings.notifyDesktop, isTrue);
    expect(app.pushStatus, PushStatus.on);
  });

  test('a denied permission leaves the switch off and sends nothing', () async {
    final (app, sent, _) = await makeApp(granted: false);
    expect(await app.enablePush(), PushResult.blocked);
    expect(puts(sent, '/api/v1/push/subscription'), isEmpty);
    expect(app.device.pushOnHere, isFalse);
    expect(app.pushStatus, PushStatus.blocked);
  });

  test('mute changes are sent once, 500 ms after the last change', () async {
    final (app, sent, _) = await makeApp();
    await app.device.setPushOnHere(true);
    sent.clear();

    await app.updateSettings((s) => s.chatPrefs['c1'] = const ChatPref(muteUntil: -1));
    await app.updateSettings((s) => s.chatPrefs['c2'] = const ChatPref(muteUntil: -1));
    await wait(200);
    expect(sent.where((s) => s.path == '/api/v1/push/muted'), isEmpty, reason: 'debounced');
    await wait(500);

    final muted = sent.where((s) => s.path == '/api/v1/push/muted').toList();
    expect(muted, hasLength(1));
    expect(muted.single.body, {
      'muted': {'c1': -1, 'c2': -1},
    });
  });

  test('a timed mute is lifted from the server when it expires', () async {
    final (app, sent, _) = await makeApp();
    await app.device.setPushOnHere(true);
    final until = DateTime.now().millisecondsSinceEpoch + 1000;
    await app.updateSettings((s) => s.chatPrefs['c1'] = ChatPref(muteUntil: until));
    await wait(700);
    expect((sent.lastWhere((s) => s.path == '/api/v1/push/muted').body as Map)['muted'], {'c1': until});

    await wait(1200);
    expect((sent.lastWhere((s) => s.path == '/api/v1/push/muted').body as Map)['muted'], isEmpty);
  });

  test('sign-in registers again when the device is on here, and not otherwise', () async {
    final (app, sent, _) = await makeApp();
    await app.pushOnSignedIn();
    expect(puts(sent, '/api/v1/push/subscription'), isEmpty);

    await app.device.setPushOnHere(true);
    await app.pushOnSignedIn();
    expect(puts(sent, '/api/v1/push/subscription'), hasLength(1));
  });

  test('sign-out removes this device row', () async {
    final (app, sent, _) = await makeApp();
    await app.device.setPushOnHere(true);
    await app.pushOnSignOut();
    expect(sent.where((s) => s.method == 'DELETE' && s.path == '/api/v1/push/subscription'), hasLength(1));
  });

  test('turning off drops the platform subscription and the server row', () async {
    final (app, sent, registrar) = await makeApp();
    await app.enablePush();
    sent.clear();

    expect(await app.disablePush(), PushResult.off);

    expect(registrar.unsubscribed, 1);
    expect(sent.where((s) => s.method == 'DELETE' && s.path == '/api/v1/push/subscription'), hasLength(1));
    expect(app.device.pushOnHere, isFalse);
    expect(app.settings.notifyDesktop, isFalse);
  });

  test('changing show sender sends the subscription again, once', () async {
    final (app, sent, _) = await makeApp();
    await app.device.setPushOnHere(true);
    await app.pushOnSignedIn();
    sent.clear();

    await app.updateSettings((s) => s.notifyShowSender = true);
    await wait(700);

    final bodies = puts(sent, '/api/v1/push/subscription');
    expect(bodies, hasLength(1));
    expect((bodies.single.body as Map)['show_sender'], isTrue);
  });

  test('show sender changed while off sends nothing', () async {
    final (app, sent, _) = await makeApp();
    await app.pushOnSignedIn();
    sent.clear();
    await app.updateSettings((s) => s.notifyShowSender = true);
    await wait(700);
    expect(puts(sent, '/api/v1/push/subscription'), isEmpty);
  });

  test('a tapped notification queues its chat for the app to open', () async {
    final (app, _, registrar) = await makeApp();
    await app.pushOnSignedIn();
    registrar.openChat('chat-9');
    await wait(10);
    expect(app.push.pendingOpen.value, 'chat-9');
  });

  test('the settings status hides on unsupported platforms and reads not set up without a server config', () async {
    final (app, _, registrar) = await makeApp();
    registrar.isSupported = false;
    expect(app.pushStatus, PushStatus.hidden);
    registrar.isSupported = true;
    app.push.config = const PushServerConfig(fcm: false);
    expect(app.pushStatus, PushStatus.notSetUp);
  });
}
