// Native end-to-end test for read and delivered receipts: two real YapApp instances (the Rust core
// over FFI, real HTTP and WebSocket) through a real gateway. Same setup as e2e_native_test.dart;
// run by `e2e/run.sh`. Skipped when the environment is not set.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/api/realtime.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/receipt_policy.dart';

final server = Platform.environment['YAP_E2E_SERVER'];
final mailFile = Platform.environment['YAP_E2E_MAIL_FILE'];
final resendKey = Platform.environment['YAP_E2E_RESEND_KEY'];

const password = 'correct horse battery staple';

/// The delivery debounce is 1.5 s; anything we expect NOT to happen is checked after this.
const quiet = Duration(seconds: 3);

Future<void> eventually(
  bool Function() check, {
  String? what,
  int seconds = 15,
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!check()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for ${what ?? 'condition'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<void> eventuallyAsync(
  Future<bool> Function() check, {
  String? what,
  int seconds = 15,
}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!await check()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for ${what ?? 'condition'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

final _usedCodes = <String, Set<String>>{};

String _emailFor(String name) =>
    resendKey != null ? 'delivered+$name@resend.dev' : '$name@example.test';

Future<String> codeFor(String email) async {
  final used = _usedCodes.putIfAbsent(email, () => {});
  for (var i = 0; i < 60; i++) {
    final code = resendKey != null
        ? await _codeFromResend(email, used)
        : _codeFromFile(email, used);
    if (code != null) {
      used.add(code);
      return code;
    }
    await Future<void>.delayed(
      Duration(milliseconds: resendKey != null ? 1500 : 100),
    );
  }
  fail('no email for $email');
}

String? _codeFromFile(String email, Set<String> used) {
  final f = File(mailFile!);
  if (!f.existsSync()) {
    return null;
  }
  for (final line in f.readAsLinesSync()) {
    final m = jsonDecode(line) as Map<String, dynamic>;
    if (m['to'] != email) continue;
    final code = RegExp(r'(\d{6})')
        .firstMatch(m['subject'] as String)
        ?.group(1);
    if (code != null && !used.contains(code)) return code;
  }
  return null;
}

Future<String?> _codeFromResend(String email, Set<String> used) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(
      Uri.parse('https://api.resend.com/emails?limit=40'),
    );
    req.headers.set('authorization', 'Bearer $resendKey');
    final res = await req.close();
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode != 200) {
      return null;
    }
    for (final m
        in (jsonDecode(body)['data'] as List).cast<Map<String, dynamic>>()) {
      if (!(m['to'] as List).contains(email)) continue;
      final code = RegExp(r'code: (\d{6})')
          .firstMatch(m['subject'] as String)
          ?.group(1);
      if (code != null && !used.contains(code)) return code;
    }
    return null;
  } finally {
    client.close(force: true);
  }
}

void _log(String line) {
  // ignore: avoid_print
  print(line);
}

String uniqueName(String prefix) =>
    '$prefix${Random().nextInt(1 << 30).toRadixString(36)}';

void main() {
  final skip = (server == null || (mailFile == null && resendKey == null))
      ? 'set YAP_E2E_SERVER and YAP_E2E_MAIL_FILE or YAP_E2E_RESEND_KEY (see e2e/run.sh)'
      : null;
  late YapCore core;

  setUpAll(() async {
    if (skip != null) return;
    core = YapCore(await openBackend());
  });

  Future<YapApp> signUp(String label) async {
    final name = uniqueName('e2e$label');
    final email = _emailFor(name);
    final app = YapApp(
      core: core,
      store: MemoryStore(),
      serverUrl: server!,
      deviceLabel: 'Test device',
    )..onBackgroundError = (e, st) => _log('[$name] background error: $e\n$st');
    await app.requestCode('signup', email);
    final ticket = await app.verifyCode('signup', email, await codeFor(email));
    await app.finishSignup(ticket: ticket, username: name, password: password);
    expect(app.phase, Phase.signedIn);
    await eventually(
      () => app.link == RealtimeStatus.online,
      what: '$name realtime connection',
      seconds: 20,
    );
    return app;
  }

  /// Opening a chat, as the chat screen does: it is open, and reading it marks it read.
  void open(YapApp app, String convId) {
    app.openConversationId = convId;
    app.markRead(app.conversation(convId)!);
  }

  void close(YapApp app) {
    if (app.openConversationId != null) app.openConversationId = null;
  }

  test(
    'delivered and read marks reach the sender, and a read-off device still sees the others\' marks',
    () => _diagnosing(() async {
      final alice = await signUp('alice');
      final bob = await signUp('bob');
      final aliceName = alice.username!;
      final bobName = bob.username!;

      // 1. A message request: nothing is sent back until Bob accepts.
      final convId = await alice.startConversation(bobName);
      await eventually(
        () => bob.conversation(convId) != null,
        what: 'the request',
      );
      await alice.send(alice.conversation(convId)!, 'hello bob');
      await eventually(
        () => bob.conversation(convId)!.messages.length == 1,
        what: 'the first message',
      );
      await Future<void>.delayed(quiet);
      expect(
        alice.conversation(convId)!.receipts,
        isEmpty,
        reason: 'nothing is sent while invited',
      );
      expect(bob.conversation(convId)!.state, ConversationState.invited);
      // Receipts are not messages and do not count as unread on either side.
      expect(alice.conversation(convId)!.messages.map((m) => m.ctl), [null]);
      expect(bob.conversation(convId)!.unread, 1);

      // 2. Accepting lets the delivered mark through, and nothing is marked read yet (the chat is
      //    not open on Bob's screen).
      await bob.accept(bob.conversation(convId)!);
      final aliceChat = alice.conversation(convId)!;
      await eventually(
        () =>
            receiptOf(aliceChat, aliceChat.messages.last) ==
            MessageReceipt.delivered,
        what: 'delivered after accepting',
      );
      expect(aliceChat.receipts[bobName]!.read, 0);
      expect(
        bob.conversation(convId)!.unread,
        1,
        reason: 'a receipt never changes unread',
      );

      // 3. Bob opens the chat: Alice sees it read.
      open(bob, convId);
      await eventually(
        () =>
            receiptOf(aliceChat, aliceChat.messages.last) ==
            MessageReceipt.read,
        what: 'read',
      );
      expect(bob.conversation(convId)!.unread, 0);

      // 4. Bob replies; Alice opens the chat, so Bob sees her read mark.
      await bob.send(bob.conversation(convId)!, 'hi alice');
      await eventually(
        () => aliceChat.messages.length == 2,
        what: "Bob's reply",
      );
      open(alice, convId);
      final bobChat = bob.conversation(convId)!;
      final bobReply = bobChat.messages.last;
      await eventually(
        () => receiptOf(bobChat, bobReply) == MessageReceipt.read,
        what: "Alice's read mark for Bob",
      );

      // 5. Bob turns read receipts off. Alice's next message arrives (delivered), but is never
      //    marked read, even though Bob has the chat open.
      bob.settings.sendRead = false;
      await alice.send(aliceChat, 'second');
      await eventually(
        () => bobChat.messages.length == 3,
        what: 'the second message',
      );
      final second = aliceChat.messages.last.seq;
      await eventually(
        () =>
            receiptOf(aliceChat, aliceChat.messages.last) ==
            MessageReceipt.delivered,
        what: 'delivered with read off',
      );
      await Future<void>.delayed(quiet);
      expect(
        aliceChat.receipts[bobName]!.read,
        lessThan(second),
        reason: 'Bob sent no read mark',
      );
      // Bob still sees Alice's read marks on his own messages.
      expect(receiptOf(bobChat, bobReply), MessageReceipt.read);
      expect(
        bobChat.receipts[aliceName]!.read,
        greaterThanOrEqualTo(bobReply.seq),
      );

      // 6. Per-chat override: read on for this chat only, while the global switch stays off.
      await bob.setChatReceipts(bobChat, delivered: null, read: true);
      await alice.send(aliceChat, 'third');
      await eventually(
        () => bobChat.messages.length == 4,
        what: 'the third message',
      );
      final third = aliceChat.messages.last.seq;
      await eventually(
        () =>
            receiptOf(aliceChat, aliceChat.messages.last) ==
            MessageReceipt.read,
        what: 'read through the per-chat override',
      );
      expect(aliceChat.receipts[bobName]!.read, greaterThanOrEqualTo(third));

      // 7. The reverse override: read off for this chat while the global switch is on.
      bob.settings.sendRead = true;
      await bob.setChatReceipts(bobChat, delivered: null, read: false);
      await alice.send(aliceChat, 'fourth');
      await eventually(
        () => bobChat.messages.length == 5,
        what: 'the fourth message',
      );
      final fourth = aliceChat.messages.last.seq;
      await eventually(
        () =>
            receiptOf(aliceChat, aliceChat.messages.last) ==
            MessageReceipt.delivered,
        what: 'delivered under the per-chat override',
      );
      await Future<void>.delayed(quiet);
      expect(
        aliceChat.receipts[bobName]!.read,
        lessThan(fourth),
        reason: 'the chat override beats the global switch',
      );

      // Nothing but ordinary messages ever reached either list, and nothing is archived as a
      // receipt: the archive holds exactly one entry per ordinary message.
      for (final c in [aliceChat, bobChat]) {
        expect(c.messages.where((m) => m.ctl != null), isEmpty);
        expect(c.last?.ctl, isNull);
      }
      final expected = [
        for (final m in aliceChat.messages)
          if (m.ctl == null) m.seq,
      ];
      var archived = <int>[];
      for (var i = 0; i < 30 && archived.length != expected.length; i++) {
        archived = [for (final e in await alice.api.archive(convId, 0)) e.seq];
        if (archived.length != expected.length) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }
      expect(
        archived,
        expected,
        reason: 'the archive holds the ordinary messages and no receipts',
      );

      close(alice);
      close(bob);
      alice.dispose();
      bob.dispose();
    }),
    skip: skip,
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'a read receipt for a chat that is open only while the app is in the background is not sent',
    () => _diagnosing(() async {
      final alice = await signUp('alice');
      final bob = await signUp('bob');
      final bobName = bob.username!;

      final convId = await alice.startConversation(bobName);
      await eventually(
        () => bob.conversation(convId) != null,
        what: 'the request',
      );
      await bob.accept(bob.conversation(convId)!);
      await alice.send(alice.conversation(convId)!, 'are you there');
      await eventually(
        () => bob.conversation(convId)!.messages.length == 1,
        what: 'the message',
      );
      final aliceChat = alice.conversation(convId)!;
      final msg = aliceChat.messages.last;
      await eventually(
        () => receiptOf(aliceChat, msg) == MessageReceipt.delivered,
        what: 'delivered',
      );

      // Bob has the chat open but the app is in the background: no read mark.
      bob.setForeground(false);
      open(bob, convId);
      await Future<void>.delayed(quiet);
      expect(receiptOf(aliceChat, msg), MessageReceipt.delivered);

      // Back in the foreground, the open chat counts as read.
      bob.setForeground(true);
      await eventually(
        () => receiptOf(aliceChat, msg) == MessageReceipt.read,
        what: 'read after returning',
      );

      close(bob);
      alice.dispose();
      bob.dispose();
    }),
    skip: skip,
    timeout: const Timeout(Duration(seconds: 90)),
  );
}

/// Reports the underlying cause of a failed call, then rethrows.
Future<void> _diagnosing(Future<void> Function() body) async {
  try {
    await body();
  } on Object catch (e) {
    // ignore: avoid_print
    print('DIAGNOSTIC: $e');
    rethrow;
  }
}
