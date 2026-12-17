// The call UI at phone (390x844) and desktop (1280x800) sizes: the controls exist with their
// labels, taps reach the app state, a group lays out without overflow, and a ring can be declined.

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/calls/call_media.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/call_session.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/call/call_screen.dart';
import 'package:yappitron/src/ui/call/calls_overlay.dart';
import 'package:yappitron/src/ui/call/incoming_call.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

import 'calls_fakes.dart';

const phone = Size(390, 844);
const desktop = Size(1280, 800);

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  ChatMessage hello(String dev, String who, String callId) => ChatMessage(
        seq: 1,
        mine: false,
        time: DateTime.now(),
        text: '',
        sender: who,
        ctl: 'call',
        data: {'id': callId, 'e': 'hello', 'dev': dev},
      );

  const callId = 'AAAAAAAAAAAAAAAAAAAAAA';

  ({YapApp app, CallSession session, FakeCallMedia media}) setUpCall(List<CallPeer> peers, {List<(String, String)> names = const []}) {
    final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://127.0.0.1:9');
    final chat = Conversation(id: 'c', peer: 'bea', state: ConversationState.joined);
    for (final (dev, who) in names) {
      app.callsOnControl(chat, hello(dev, who, callId), live: true);
    }
    final media = FakeCallMedia()..peerList = peers;
    final session = CallSession(
      conversationId: 'c',
      callId: callId,
      callIdBytes: Uint8List(16),
      groupId: Uint8List(16),
      startedByMe: true,
      media: media,
    )..state = CallState.connected;
    app.calls.session = session;
    return (app: app, session: session, media: media);
  }

  /// Pumps [child] at [size] with semantics on. The caller disposes the handle at the end of the test.
  Future<SemanticsHandle> pumpAt(WidgetTester tester, Size size, Widget child) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(theme: yapTheme(Brightness.light), home: child));
    await tester.pump();
    return semantics;
  }

  CallPeer local({bool mic = false, bool speaking = false}) =>
      CallPeer(identity: 'me-device', isLocal: true, micOn: mic, speaking: speaking);
  CallPeer remote(String dev, {bool mic = true, bool speaking = false, bool decryptFailed = false}) =>
      CallPeer(identity: dev, isLocal: false, micOn: mic, speaking: speaking, decryptFailed: decryptFailed);

  for (final entry in {'phone': phone, 'desktop': desktop}.entries) {
    group('call screen at ${entry.key} size', () {
      testWidgets('alone in the call: waiting line, self view, every control labelled', (tester) async {
        final s = setUpCall([local()]);
        final sem = await pumpAt(tester, entry.value, CallScreen(app: s.app, session: s.session, title: 'Bea'));
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Waiting for others to join'), findsOneWidget);
        for (final label in ['Unmute microphone', 'Turn camera on', 'Share screen', 'Leave call']) {
          expect(find.bySemanticsLabel(label), findsWidgets, reason: label);
        }
        // Every control is a 48 dp target at least.
        final targets = find.byWidgetPredicate((w) => w is SizedBox && w.width == YapSpace.tapTarget && w.height == YapSpace.tapTarget);
        expect(targets, findsNWidgets(4));
        expect(find.byTooltip('Minimise call'), findsOneWidget);
        sem.dispose();
      });

      testWidgets('two people: the other person fills the stage, my picture is a small corner view', (tester) async {
        final s = setUpCall(
          [local(), remote('dev-bea')],
          names: [('dev-bea', 'bea')],
        );
        final sem = await pumpAt(tester, entry.value, CallScreen(app: s.app, session: s.session, title: 'Bea'));
        expect(tester.takeException(), isNull);
        expect(find.bySemanticsLabel(RegExp('bea, microphone on')), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('You, microphone off')), findsOneWidget);
        expect(find.text('Encrypted end to end'), findsOneWidget);
        sem.dispose();
      });

      testWidgets('a group of five lays out in a grid with no overflow; an unknown device is never shown by its id', (tester) async {
        final names = [for (var i = 0; i < 4; i++) ('dev-$i', 'user$i')];
        final s = setUpCall(
          [local(), for (var i = 0; i < 4; i++) remote('dev-$i', speaking: i == 1), remote('unknown-device-id')],
          names: names,
        );
        final sem = await pumpAt(tester, entry.value, CallScreen(app: s.app, session: s.session, title: 'Friends'));
        expect(tester.takeException(), isNull);
        for (var i = 0; i < 4; i++) {
          expect(find.bySemanticsLabel(RegExp('user$i')), findsOneWidget);
        }
        expect(find.textContaining('unknown-device-id'), findsNothing);
        expect(find.bySemanticsLabel(RegExp('Participant, ')), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('speaking')), findsOneWidget);
        sem.dispose();
      });

      testWidgets('a tap on microphone and leave reaches the call state', (tester) async {
        final s = setUpCall([local(), remote('dev-bea')], names: [('dev-bea', 'bea')]);
        final sem = await pumpAt(tester, entry.value, CallScreen(app: s.app, session: s.session, title: 'Bea'));
        await tester.tap(find.bySemanticsLabel('Unmute microphone').first);
        await tester.pump();
        expect(s.media.log, contains('mic:true'));
        expect(s.session.mic, isTrue);
        await tester.tap(find.byTooltip('Minimise call'));
        await tester.pump();
        expect(s.session.screenOpen, isFalse);
        sem.dispose();
      });
    });
  }

  testWidgets('a ring can be declined on this device only', (tester) async {
    final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://127.0.0.1:9');
    final chat = Conversation(id: 'c', peer: 'bea', state: ConversationState.joined);
    chat.incomingCall = IncomingCall(callId: callId, from: 'bea', at: DateTime.now());
    final sem = await pumpAt(tester, phone, Scaffold(body: IncomingCallBanner(app: app, conversation: chat)));
    expect(find.bySemanticsLabel(RegExp('bea is calling')), findsOneWidget);
    expect(find.text('Join'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    await tester.tap(find.text('Decline'));
    await tester.pump();
    expect(chat.incomingCall, isNull);
    sem.dispose();
  });

  testWidgets('the ring shows over the app, from any screen, when it arrives', (tester) async {
    final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://127.0.0.1:9');
    final chat = Conversation(id: 'c', peer: 'bea', state: ConversationState.joined);
    app.debugAddConversation(chat);
    final sem = await pumpAt(
      tester,
      phone,
      CallsOverlay(app: app, child: const Scaffold(body: Text('the app'))),
    );
    expect(find.bySemanticsLabel(RegExp('is calling')), findsNothing);
    chat.incomingCall = IncomingCall(callId: callId, from: 'bea', at: DateTime.now());
    app.notifyListeners();
    await tester.pump();
    expect(find.bySemanticsLabel(RegExp('bea is calling')), findsOneWidget);
    sem.dispose();
  });

  testWidgets('the ring shows when the overlay sits in MaterialApp.builder, as the app mounts it', (tester) async {
    final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://127.0.0.1:9');
    final chat = Conversation(id: 'c', peer: 'bea', state: ConversationState.joined);
    app.debugAddConversation(chat);
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: yapTheme(Brightness.light),
      builder: (context, child) => CallsOverlay(app: app, child: child!),
      home: const Scaffold(body: Text('the app')),
    ));
    chat.incomingCall = IncomingCall(callId: callId, from: 'bea', at: DateTime.now());
    app.notifyListeners();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel(RegExp('bea is calling')), findsOneWidget);
    semantics.dispose();
  });
}
