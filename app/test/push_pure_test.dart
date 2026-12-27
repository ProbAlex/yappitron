// Push notifications without the core: the desktop-browser gate, the subscription body the server
// reads, and the service worker file (no fetch listener, ever).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/push/push_base.dart';

void main() {
  group('isDesktopBrowser', () {
    const iPhone =
        'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) '
        'Version/17.0 Mobile/15E148 Safari/604.1';
    const iPad =
        'Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) '
        'Version/17.0 Mobile/15E148 Safari/604.1';
    const iPadDesktopMode =
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) '
        'Version/17.0 Safari/605.1.15';
    const androidChrome =
        'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) '
        'Chrome/120.0.0.0 Mobile Safari/537.36';
    const androidTablet =
        'Mozilla/5.0 (Linux; Android 14; SM-X700) AppleWebKit/537.36 (KHTML, like Gecko) '
        'Chrome/120.0.0.0 Safari/537.36';
    const macSafari =
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) '
        'Version/17.0 Safari/605.1.15';
    const firefoxLinux = 'Mozilla/5.0 (X11; Linux x86_64; rv:121.0) Gecko/20100101 Firefox/121.0';
    const chromeWindows =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
        'Chrome/120.0.0.0 Safari/537.36';
    const edgeWindows = '$chromeWindows Edg/120.0.0.0';

    // (name, UA, coarse pointer, width, UA-CH mobile flag, expected)
    const table = <(String, String, bool, double, bool, bool)>[
      ('iPhone Safari', iPhone, true, 390, false, false),
      ('iPad Safari', iPad, true, 1024, false, false),
      ('iPad in desktop mode', iPadDesktopMode, true, 1194, false, false),
      ('Android Chrome phone', androidChrome, true, 412, false, false),
      ('Android tablet', androidTablet, true, 800, false, false),
      ('phone that only sets the UA-CH flag', chromeWindows, false, 1000, true, false),
      ('desktop Safari on a Mac', macSafari, false, 1440, false, true),
      ('Firefox on Linux', firefoxLinux, false, 1280, false, true),
      ('Chrome on Windows', chromeWindows, false, 1920, false, true),
      ('Edge on Windows', edgeWindows, false, 1600, false, true),
      ('touch laptop, wide window', chromeWindows, true, 1280, false, true),
      ('desktop window, narrow', chromeWindows, false, 600, false, true),
    ];
    for (final (name, ua, coarse, width, mobile, expected) in table) {
      test(name, () {
        expect(isDesktopBrowser(userAgent: ua, hasCoarsePointer: coarse, width: width, uaMobile: mobile), expected);
      });
    }
  });

  group('pushSubscriptionBody', () {
    test('a web subscription has the keys the server reads', () {
      final body = pushSubscriptionBody(
        const WebPushRegistration(endpoint: 'https://push.example/x', p256dh: 'AAA', auth: 'BBB'),
        showSender: false,
        muted: {'c1': -1},
      );
      expect(body, {
        'kind': 'web',
        'endpoint': 'https://push.example/x',
        'p256dh': 'AAA',
        'auth': 'BBB',
        'show_sender': false,
        'muted': {'c1': -1},
      });
    });

    test('an FCM token has the platform and no endpoint', () {
      final body = pushSubscriptionBody(
        const FcmRegistration(token: 'tok', platform: 'ios'),
        showSender: true,
        muted: const {},
      );
      expect(body, {'kind': 'fcm', 'token': 'tok', 'platform': 'ios', 'show_sender': true, 'muted': {}});
    });

    test('an APNs token has kind apns, token, sandbox, show_sender and muted', () {
      final body = pushSubscriptionBody(
        const ApnsRegistration(token: 'aabbccdd', sandbox: true),
        showSender: true,
        muted: {'c2': -1},
      );
      expect(body, {
        'kind': 'apns',
        'token': 'aabbccdd',
        'sandbox': true,
        'show_sender': true,
        'muted': {'c2': -1},
      });
    });
  });

  group('web/sw.js', () {
    // Comments may mention anything; only code counts.
    final code = File('web/sw.js').readAsLinesSync().map((l) => l.replaceFirst(RegExp(r'//.*$'), '')).join('\n');

    test('has no fetch listener, in any form', () {
      expect(code.contains('fetch'), isFalse, reason: 'a fetch handler would bring back the stale-app bug');
      expect(RegExp(r'''addEventListener\(\s*['"]fetch''').hasMatch(code), isFalse);
      expect(RegExp(r'onfetch').hasMatch(code), isFalse);
    });

    test('listens only for push and notificationclick', () {
      final listeners = RegExp(r'''addEventListener\(\s*['"](\w+)['"]''')
          .allMatches(code)
          .map((m) => m.group(1))
          .toSet();
      expect(listeners, {'push', 'notificationclick'});
    });

    test('never puts message content into a notification', () {
      expect(code.contains('body: call ?'), isTrue);
      expect(RegExp(r'\.text\b|message\.body|\bplaintext\b').hasMatch(code), isFalse);
    });
  });
}
