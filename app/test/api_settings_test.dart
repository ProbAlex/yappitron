// Request shapes of the privacy, blocks, settings and account endpoints, checked against a mock
// HTTP client. No server needed.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yappitron/src/api/api_client.dart';

http.Response json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  test('privacy: GET reads both flags, PUT sends them by name', () async {
    final seen = <http.Request>[];
    final api = ApiClient('https://yap.test', client: MockClient((r) async {
      seen.add(r);
      return r.method == 'GET'
          ? json({'allow_requests': 'nobody', 'allow_groups': 'everyone'})
          : http.Response('', 204);
    }));
    api.token = 't';
    final p = await api.getPrivacy();
    expect(p.allowRequests, 'nobody');
    expect(p.allowGroups, 'everyone');
    await api.putPrivacy(allowRequests: 'everyone', allowGroups: 'nobody');
    expect(seen.last.method, 'PUT');
    expect(seen.last.url.path, '/api/v1/account/privacy');
    expect(jsonDecode(seen.last.body), {'allow_requests': 'everyone', 'allow_groups': 'nobody'});
    expect(seen.last.headers['authorization'], 'Bearer t');
  });

  test('blocks: list, block and unblock use the username in the path', () async {
    final seen = <http.Request>[];
    final api = ApiClient('https://yap.test', client: MockClient((r) async {
      seen.add(r);
      return r.method == 'GET' ? json({'blocked': ['carol']}) : http.Response('', 204);
    }));
    expect(await api.blocks(), ['carol']);
    await api.block('carol');
    expect(seen.last.method, 'PUT');
    expect(seen.last.url.path, '/api/v1/blocks/carol');
    await api.unblock('carol');
    expect(seen.last.method, 'DELETE');
    expect(seen.last.url.path, '/api/v1/blocks/carol');
  });

  test('settings: a read gives the version and the sealed data, or null with version 0', () async {
    final data = Uint8List.fromList([1, 2, 250]);
    final api = ApiClient('https://yap.test', client: MockClient((r) async {
      return json({'version': 4, 'data': base64Url.encode(data).replaceAll('=', '')});
    }));
    final r = await api.getSettings();
    expect(r.version, 4);
    expect(r.data, data);

    final empty = ApiClient('https://yap.test', client: MockClient((r) async => json({'version': 0, 'data': null})));
    final none = await empty.getSettings();
    expect(none.version, 0);
    expect(none.data, isNull);
  });

  test('settings: a write that is accepted returns the new version', () async {
    final api = ApiClient('https://yap.test', client: MockClient((r) async {
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      expect(body['version'], 4);
      expect(body['data'], isA<String>());
      return json({'version': 5});
    }));
    final result = await api.putSettings(version: 4, data: Uint8List.fromList([9]));
    expect(result, isA<SettingsSaved>());
    expect((result as SettingsSaved).version, 5);
  });

  test('settings: a 409 comes back as a conflict with the current copy, not as an error', () async {
    final current = Uint8List.fromList([7, 7]);
    final api = ApiClient('https://yap.test', client: MockClient((r) async {
      return json({
        'error': 'settings changed',
        'version': 6,
        'data': base64Url.encode(current).replaceAll('=', ''),
      }, 409);
    }));
    final result = await api.putSettings(version: 4, data: Uint8List.fromList([1]));
    expect(result, isA<SettingsConflict>());
    final c = result as SettingsConflict;
    expect(c.version, 6);
    expect(c.data, current);
  });

  test('settings: other failures still throw, with the server message', () async {
    final api = ApiClient('https://yap.test', client: MockClient((r) async => json({'error': 'settings are limited to 64 KB'}, 413)));
    await expectLater(
      api.putSettings(version: 1, data: Uint8List.fromList([1])),
      throwsA(isA<ApiException>().having((e) => e.status, 'status', 413)),
    );
  });

  test('account deletion sends the typed username and is not retried', () async {
    var calls = 0;
    final api = ApiClient('https://yap.test', client: MockClient((r) async {
      calls++;
      expect(r.method, 'DELETE');
      expect(r.url.path, '/api/v1/account');
      expect(jsonDecode(r.body), {'username': 'e2ealice'});
      throw http.ClientException('connection reset');
    }));
    await expectLater(api.deleteAccount('e2ealice'), throwsA(isA<ApiException>()));
    expect(calls, 1, reason: 'a lost reply must not send the delete twice');
  });

  test('prune and archive delete send their bodies', () async {
    final seen = <http.Request>[];
    final api = ApiClient('https://yap.test', client: MockClient((r) async {
      seen.add(r);
      return http.Response('', 204);
    }));
    await api.prune('c1', 42);
    expect(seen.last.url.path, '/api/v1/conversations/c1/prune');
    expect(jsonDecode(seen.last.body), {'upto_seq': 42});
    await api.deleteArchive('c1', [3, 4]);
    expect(seen.last.method, 'DELETE');
    expect(seen.last.url.path, '/api/v1/archive/c1');
    expect(jsonDecode(seen.last.body), {'seqs': [3, 4]});
  });
}
