// Resilience tests for YapApp.boot():
// - unexpected storage / secure-storage errors must never leave the app stuck on Phase.booting
// - network failure with a cached local device opens the offline session cleanly

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';

class _ThrowingSecretStore extends MemoryStore {
  _ThrowingSecretStore({this.throwOnGetSecret = false, this.throwOnSecretKey = false});
  final bool throwOnGetSecret;
  final bool throwOnSecretKey;

  @override
  Future<String?> getSecret(String name) async {
    if (throwOnGetSecret) throw StateError('corrupt webcrypto keystore');
    return super.getSecret(name);
  }

  @override
  Future<Uint8List> secretKey(String name) async {
    if (throwOnSecretKey) throw StateError('storage unavailable');
    return super.secretKey(name);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  test('boot recovers to signedOut when getSecret throws unexpectedly', () async {
    final store = _ThrowingSecretStore(throwOnGetSecret: true);
    await store.putString('last_user', 'alice');
    final app = YapApp(core: core, store: store, serverUrl: 'http://127.0.0.1:9');
    final errors = <Object>[];
    app.onBackgroundError = (e, _) => errors.add(e);
    addTearDown(app.dispose);

    await app.boot();

    expect(app.phase, Phase.signedOut);
    expect(errors, isNotEmpty);
  });

  test('boot recovers to signedOut with a notice when _enterSession throws non-ApiException', () async {
    final store = _ThrowingSecretStore(throwOnSecretKey: true);
    await store.putString('last_user', 'alice');
    await store.putSecret('session.alice', 'tok-123');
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
    expect(app.api.token, isNull);
    expect(app.notice, isNotNull);
    expect(errors, isNotEmpty);
  });

  test('boot enters offline session quickly when server is unreachable and local cache exists', () async {
    final store = MemoryStore();
    await store.putString('last_user', 'alice');
    await store.putSecret('session.alice', 'tok-123');
    final localKey = await store.secretKey('local.alice');
    final histKey = randomBytes(32);
    await store.putSecret('hist.alice', base64.encode(histKey));
    final dev = core.deviceNew('alice/d1');
    final devBlob = core.deviceExport(dev, localKey);
    core.deviceFree(dev);
    await store.putBytes('device.alice', devBlob);
    await store.putString('deviceid.alice', 'dev-1');

    var meAttempts = 0;
    final app = YapApp(core: core, store: store, serverUrl: 'http://127.0.0.1:9');
    app.api = ApiClient(
      'http://127.0.0.1:9',
      client: MockClient((req) async {
        if (req.url.path == '/api/v1/me') {
          meAttempts++;
          throw http.ClientException('connection timed out');
        }
        return http.Response('{}', 503);
      }),
    );
    addTearDown(app.dispose);

    await app.boot();

    expect(app.phase, Phase.signedIn);
    expect(app.username, 'alice');
    // Cached local device must not retry /me twice before opening offline cache.
    expect(meAttempts, 1);
  });
}
