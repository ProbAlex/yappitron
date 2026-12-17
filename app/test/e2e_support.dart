// Shared helpers for the native end-to-end tests (e2e_native_test.dart, e2e_groups_native_test.dart).
// Not a test file itself: the environment, verification-code lookup, and a sign-up helper.
// See e2e/run.sh for the environment these read.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/api/realtime.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';

final server = Platform.environment['YAP_E2E_SERVER'];
final mailFile = Platform.environment['YAP_E2E_MAIL_FILE'];
final resendKey = Platform.environment['YAP_E2E_RESEND_KEY'];

/// The throwaway Postgres container the local runner started (tests that simulate an older
/// account tamper with the database). Null when running against a deployed server.
final pgContainer = Platform.environment['YAP_E2E_PG'];

/// Where the local gateway keeps encrypted attachments (set by `e2e/run.sh`), so tests can look
/// at what is actually stored. Null against a deployed server.
final blobDir = Platform.environment['YAP_E2E_BLOB_DIR'];

Future<String> sql(String statement) async {
  final r = await Process.run('docker', ['exec', pgContainer!, 'psql', '-U', 'postgres', '-d', 'yape2e', '-Atc', statement]);
  if (r.exitCode != 0) fail('sql failed: ${r.stderr}');
  return (r.stdout as String).trim();
}
const password = 'correct horse battery staple';

/// Poll until [check] is true.
Future<void> eventually(bool Function() check, {String? what, int seconds = 15}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!check()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting for ${what ?? 'condition'}');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// Codes already handed out per address, so a second request returns the NEW code.
final _usedCodes = <String, Set<String>>{};

String _emailFor(String name) => resendKey != null ? 'delivered+$name@resend.dev' : '$name@example.test';

/// Like [eventually], for a check that has to await something (a database query).
Future<void> eventuallyAsync(Future<bool> Function() check, {String? what, int seconds = 15}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!await check()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting for ${what ?? 'condition'}');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Future<String> codeFor(String email) async {
  final used = _usedCodes.putIfAbsent(email, () => {});
  for (var i = 0; i < 60; i++) {
    final code = resendKey != null ? await _codeFromResend(email, used) : _codeFromFile(email, used);
    if (code != null) {
      used.add(code);
      return code;
    }
    await Future<void>.delayed(Duration(milliseconds: resendKey != null ? 1500 : 100)); // Resend allows 2 requests/s
  }
  fail('no email for $email');
}

String? _codeFromFile(String email, Set<String> used) {
  final f = File(mailFile!);
  if (!f.existsSync()) return null;
  for (final line in f.readAsLinesSync()) {
    final m = jsonDecode(line) as Map<String, dynamic>;
    if (m['to'] != email) continue;
    final code = RegExp(r'(\d{6})').firstMatch(m['subject'] as String)?.group(1);
    if (code != null && !used.contains(code)) return code;
  }
  return null;
}

Future<String?> _codeFromResend(String email, Set<String> used) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(Uri.parse('https://api.resend.com/emails?limit=40'));
    req.headers.set('authorization', 'Bearer $resendKey');
    final res = await req.close();
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode != 200) {
      // ignore: avoid_print
      print('Resend API answered ${res.statusCode}: ${body.substring(0, body.length.clamp(0, 120))}');
      return null;
    }
    for (final m in (jsonDecode(body)['data'] as List).cast<Map<String, dynamic>>()) {
      if (!(m['to'] as List).contains(email)) continue;
      final code = RegExp(r'code: (\d{6})').firstMatch(m['subject'] as String)?.group(1);
      if (code != null && !used.contains(code)) return code;
    }
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Run a test body; if it fails with a network error, print the underlying cause too.
Future<void> diagnosing(Future<void> Function() body) async {
  try {
    await body();
  } on ApiException catch (e) {
    // ignore: avoid_print
    print('DIAGNOSTIC: ${e.message} (status ${e.status}), cause: ${e.cause}');
    rethrow;
  }
}

String uniqueName(String prefix) => '$prefix${Random().nextInt(1 << 30).toRadixString(36)}';


/// Why the native end-to-end tests are skipped here (null when they can run).
String? get e2eSkipReason => (server == null || (mailFile == null && resendKey == null))
    ? 'set YAP_E2E_SERVER and YAP_E2E_MAIL_FILE or YAP_E2E_RESEND_KEY (see e2e/run.sh)'
    : null;

/// The Rust core over FFI, for a test file's setUpAll.
Future<YapCore> openCore() async => YapCore(await openBackend());

/// Sign up a new account named after [label] on a fresh device and wait until its live
/// connection is up. Returns the app, its on-device store and the username.
Future<(YapApp, MemoryStore, String)> signUpApp(YapCore core, String label) async {
  final name = uniqueName('e2e$label');
  final email = _emailFor(name);
  final store = MemoryStore();
  final app = YapApp(core: core, store: store, serverUrl: server!, deviceLabel: 'Test device')
    // ignore: avoid_print
    ..onBackgroundError = (e, st) => print('[$name] background error: $e\n$st');
  await app.requestCode('signup', email);
  final ticket = await app.verifyCode('signup', email, await codeFor(email));
  await app.finishSignup(ticket: ticket, username: name, password: password);
  expect(app.phase, Phase.signedIn);
  await eventually(() => app.link == RealtimeStatus.online, what: '$name realtime connection to come online', seconds: 20);
  return (app, store, name);
}
