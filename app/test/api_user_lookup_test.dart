// The exact-name lookup: the API call (checked against a mock HTTP client) and the app-level
// memory of each answer. No server needed.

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

http.Response json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

class _NoCore implements CoreBackend {
  @override
  Uint8List call(Uint8List request) => throw StateError('no core in this test');

  @override
  Future<Uint8List> callAsync(Uint8List request) async => call(request);
}

void main() {
  group('ApiClient.lookupUser', () {
    test(
      'asks for the name in the path, and for=group only when asked',
      () async {
        final seen = <http.Request>[];
        final api = ApiClient(
          'https://yap.test',
          client: MockClient((r) async {
            seen.add(r);
            return json({'username': 'carol_99'});
          }),
        );
        api.token = 't';
        expect(await api.lookupUser('carol_99'), 'carol_99');
        expect(seen.last.method, 'GET');
        expect(seen.last.url.path, '/api/v1/users/carol_99');
        expect(seen.last.url.query, isEmpty);
        expect(seen.last.headers['authorization'], 'Bearer t');

        expect(await api.lookupUser('carol_99', forGroup: true), 'carol_99');
        expect(seen.last.url.path, '/api/v1/users/carol_99');
        expect(seen.last.url.query, 'for=group');
      },
    );

    test('a 404 is null, not an error', () async {
      final api = ApiClient(
        'https://yap.test',
        client: MockClient((r) async => json({'error': 'no such user'}, 404)),
      );
      expect(await api.lookupUser('nobody_here'), isNull);
    });

    test('other errors throw like the rest of the client', () async {
      final limited = ApiClient(
        'https://yap.test',
        client: MockClient(
          (r) async => json({'error': 'too many requests'}, 429),
        ),
      );
      await expectLater(
        limited.lookupUser('carol_99'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 429)),
      );

      final gone = ApiClient(
        'https://yap.test',
        client: MockClient((r) async => json({'error': 'x'}, 401)),
      );
      await expectLater(
        gone.lookupUser('carol_99'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 401)),
      );
    });
  });

  group('YapApp.lookupUser', () {
    YapApp appWith(MockClient client) {
      final app = YapApp(
        core: YapCore(_NoCore()),
        store: MemoryStore(),
        serverUrl: 'https://yap.test',
      );
      app.api = ApiClient('https://yap.test', client: client);
      return app;
    }

    test(
      'trims and lowercases, then asks once and remembers the answer',
      () async {
        var calls = 0;
        final app = appWith(
          MockClient((r) async {
            calls++;
            return json({'username': 'carol_99'});
          }),
        );
        expect(await app.lookupUser('  Carol_99 '), 'carol_99');
        expect(await app.lookupUser('carol_99'), 'carol_99');
        expect(calls, 1);
      },
    );

    test('a "no" is remembered too', () async {
      var calls = 0;
      final app = appWith(
        MockClient((r) async {
          calls++;
          return json({'error': 'no such user'}, 404);
        }),
      );
      expect(await app.lookupUser('carol_99'), isNull);
      expect(await app.lookupUser('carol_99'), isNull);
      expect(calls, 1);
    });

    test('chat and group answers are kept apart', () async {
      final asked = <String>[];
      final app = appWith(
        MockClient((r) async {
          asked.add(r.url.query);
          return r.url.query == 'for=group'
              ? json({'error': 'no such user'}, 404)
              : json({'username': 'carol_99'});
        }),
      );
      expect(await app.lookupUser('carol_99'), 'carol_99');
      expect(await app.lookupUser('carol_99', forGroup: true), isNull);
      expect(asked, ['', 'for=group']);
    });

    test('obviously invalid names are refused without a request', () async {
      var calls = 0;
      final app = appWith(
        MockClient((r) async {
          calls++;
          return json({'username': 'x'});
        }),
      );
      for (final bad in [
        '',
        'ab',
        List.filled(25, 'a').join(),
        'bob smith',
        'bob-smith',
        '_bob',
        'bob_',
        'bo__b',
        'bób_ss',
        'bob@x',
      ]) {
        expect(await app.lookupUser(bad), isNull, reason: bad);
      }
      expect(calls, 0);
    });

    test('an answer is forgotten after a minute', () async {
      var calls = 0;
      final app = appWith(
        MockClient((r) async {
          calls++;
          return json({'username': 'carol_99'});
        }),
      );
      var now = DateTime(2026, 12, 17, 12);
      app.lookupClock = () => now;
      await app.lookupUser('carol_99');
      now = now.add(const Duration(seconds: 59));
      await app.lookupUser('carol_99');
      expect(calls, 1);
      now = now.add(const Duration(seconds: 2));
      await app.lookupUser('carol_99');
      expect(calls, 2);
    });

    test('a failed request throws and is not remembered', () async {
      var calls = 0;
      final app = appWith(
        MockClient((r) async {
          calls++;
          if (calls == 1) return json({'error': 'too many requests'}, 429);
          return json({'username': 'carol_99'});
        }),
      );
      await expectLater(
        app.lookupUser('carol_99'),
        throwsA(isA<ApiException>()),
      );
      expect(await app.lookupUser('carol_99'), 'carol_99');
      expect(calls, 2);
    });
  });
}
