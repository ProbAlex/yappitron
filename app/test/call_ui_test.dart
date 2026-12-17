// The call UI at phone (390x844) and desktop (1280x800) sizes, at the largest text scale and with
// reduced motion: the layouts (one, two, four and ten people), the self view, the speaking ring,
// the control states and their taps, the auto-hide of the bar, the permission and connection
// states, and the incoming card (bottom on a phone, top right on a desktop).

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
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
import 'package:yappitron/src/ui/strings/calls.dart';
import 'package:yappitron/src/ui/theme/live_glow.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

import 'calls_fakes.dart';
import 'ui_test_harness.dart' show largeText;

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

  ({YapApp app, CallSession session, FakeCallMedia media}) setUpCall(
    List<CallPeer> peers, {
    List<(String, String)> names = const [],
    bool connecting = false,
  }) {
    final app = YapApp(
      core: core,
      store: MemoryStore(),
      serverUrl: 'http://127.0.0.1:9',
    );
    final chat = Conversation(
      id: 'c',
      peer: 'bea',
      state: ConversationState.joined,
    );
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
    )..state = connecting ? CallState.connecting : CallState.connected;
    app.calls.session = session;
    return (app: app, session: session, media: media);
  }

  /// Pumps [child] at [size] with the text scale and motion setting given. With [semantics] on (the
  /// default) the screen reader tree is built, which also turns the control bar's auto-hide off.
  Future<SemanticsHandle?> pumpAt(
    WidgetTester tester,
    Size size,
    Widget child, {
    double scale = 1,
    bool reduceMotion = false,
    bool semantics = true,
    Brightness brightness = Brightness.light,
  }) async {
    final handle = semantics ? tester.ensureSemantics() : null;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData.fromView(tester.view).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: reduceMotion,
        ),
        child: MaterialApp(theme: yapTheme(brightness), home: child),
      ),
    );
    await tester.pump();
    return handle;
  }

  CallPeer local({bool mic = false, bool speaking = false}) => CallPeer(
    identity: 'me-device',
    isLocal: true,
    micOn: mic,
    speaking: speaking,
  );
  CallPeer remote(
    String dev, {
    bool mic = true,
    bool speaking = false,
    bool decryptFailed = false,
  }) => CallPeer(
    identity: dev,
    isLocal: false,
    micOn: mic,
    speaking: speaking,
    decryptFailed: decryptFailed,
  );

  /// The semantics flag "toggled" of the node with [label].
  bool toggledOn(WidgetTester tester, String label) =>
      tester
          .getSemantics(find.bySemanticsLabel(label).first)
          .flagsCollection
          .isToggled ==
      ui.Tristate.isTrue;

  for (final entry in {'phone': phone, 'desktop': desktop}.entries) {
    group('call screen at ${entry.key} size', () {
      testWidgets(
        'alone in the call: waiting line, self view, every control labelled',
        (tester) async {
          final s = setUpCall([local()]);
          final sem = await pumpAt(
            tester,
            entry.value,
            CallScreen(app: s.app, session: s.session, title: 'Bea'),
          );
          expect(tester.takeException(), isNull);
          expect(
            find.textContaining('Waiting for others to join'),
            findsOneWidget,
          );
          for (final label in [
            'Unmute microphone',
            'Turn camera on',
            'Share screen',
            'Leave call',
          ]) {
            expect(find.bySemanticsLabel(label), findsWidgets, reason: label);
          }
          // Every control is a 48 dp target at least: mic, camera, screen share and leave.
          final targets = find.byWidgetPredicate(
            (w) =>
                w is SizedBox &&
                w.width == YapSpace.tapTarget &&
                w.height == YapSpace.tapTarget,
          );
          expect(targets, findsNWidgets(4));
          expect(find.byTooltip('Minimise call'), findsOneWidget);
          sem!.dispose();
        },
      );

      testWidgets(
        'two people split the stage: both pictures, my picture once, the encryption badge',
        (tester) async {
          final s = setUpCall(
            [local(), remote('dev-bea')],
            names: [('dev-bea', 'bea')],
          );
          final sem = await pumpAt(
            tester,
            entry.value,
            CallScreen(app: s.app, session: s.session, title: 'Bea'),
          );
          expect(tester.takeException(), isNull);
          expect(
            find.bySemanticsLabel(RegExp('bea, microphone on')),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel(RegExp('You, microphone off')),
            findsOneWidget,
          );
          expect(find.text('End-to-end encrypted'), findsOneWidget);
          sem!.dispose();
        },
      );

      for (final people in [4, 10]) {
        testWidgets(
          'a group of $people lays out in a grid with no overflow, every tile in the tree',
          (tester) async {
            final remotes = people - 1;
            final names = [
              for (var i = 0; i < remotes; i++) ('dev-$i', 'user$i'),
            ];
            final s = setUpCall([
              local(),
              for (var i = 0; i < remotes; i++)
                remote('dev-$i', speaking: i == 1),
            ], names: names);
            final sem = await pumpAt(
              tester,
              entry.value,
              CallScreen(app: s.app, session: s.session, title: 'Friends'),
            );
            expect(tester.takeException(), isNull);
            for (var i = 0; i < remotes; i++) {
              expect(
                find.bySemanticsLabel(RegExp('user$i')),
                findsOneWidget,
                reason: 'user$i',
              );
            }
            expect(
              find.bySemanticsLabel(RegExp('You, microphone off')),
              findsOneWidget,
            );
            expect(find.bySemanticsLabel(RegExp('speaking')), findsOneWidget);
            sem!.dispose();
          },
        );
      }

      testWidgets('an unknown device is never shown by its id', (tester) async {
        final s = setUpCall(
          [local(), remote('dev-0'), remote('unknown-device-id')],
          names: [('dev-0', 'user0')],
        );
        final sem = await pumpAt(
          tester,
          entry.value,
          CallScreen(app: s.app, session: s.session, title: 'Friends'),
        );
        expect(tester.takeException(), isNull);
        expect(find.textContaining('unknown-device-id'), findsNothing);
        expect(find.bySemanticsLabel(RegExp('Participant, ')), findsOneWidget);
        sem!.dispose();
      });

      testWidgets(
        'the largest text scale keeps the call readable without overflow',
        (tester) async {
          final s = setUpCall(
            [local(), remote('dev-bea')],
            names: [('dev-bea', 'bea')],
          );
          final sem = await pumpAt(
            tester,
            entry.value,
            CallScreen(app: s.app, session: s.session, title: 'Bea'),
            scale: largeText,
          );
          expect(tester.takeException(), isNull);
          expect(find.bySemanticsLabel(RegExp('Leave call')), findsWidgets);
          sem!.dispose();
        },
      );

      testWidgets('a tap on microphone and minimise reach the call state', (
        tester,
      ) async {
        final s = setUpCall(
          [local(), remote('dev-bea')],
          names: [('dev-bea', 'bea')],
        );
        final sem = await pumpAt(
          tester,
          entry.value,
          CallScreen(app: s.app, session: s.session, title: 'Bea'),
        );
        await tester.tap(find.bySemanticsLabel('Unmute microphone').first);
        await tester.pump();
        expect(s.media.log, contains('mic:true'));
        expect(s.session.mic, isTrue);
        await tester.tap(find.byTooltip('Minimise call'));
        await tester.pump();
        expect(s.session.screenOpen, isFalse);
        sem!.dispose();
      });
    });
  }

  testWidgets(
    'controls: the on state is toggled and filled, the off state is not toggled, leave is not a toggle',
    (tester) async {
      final s = setUpCall(
        [local(mic: true), remote('dev-bea')],
        names: [('dev-bea', 'bea')],
      );
      s.session.mic = true;
      final sem = await pumpAt(
        tester,
        phone,
        CallScreen(app: s.app, session: s.session, title: 'Bea'),
      );
      expect(toggledOn(tester, 'Mute microphone'), isTrue);
      expect(toggledOn(tester, 'Turn camera on'), isFalse);
      expect(
        tester
            .getSemantics(find.bySemanticsLabel('Leave call').first)
            .flagsCollection
            .isToggled,
        ui.Tristate.none,
      );
      sem!.dispose();
    },
  );

  testWidgets(
    'speaking ring: only the speaker glows, and only while motion is on',
    (tester) async {
      final s = setUpCall(
        [local(), remote('dev-bea', speaking: true)],
        names: [('dev-bea', 'bea')],
      );
      var sem = await pumpAt(
        tester,
        desktop,
        CallScreen(app: s.app, session: s.session, title: 'Bea'),
      );
      final glowing = tester
          .widgetList<LiveGlow>(find.byType(LiveGlow))
          .where((g) => g.active);
      expect(glowing, hasLength(1));
      sem!.dispose();

      // Reduced motion: the speaker keeps an accent border, and nothing glows or moves.
      s.media.peerList = [local(), remote('dev-bea', speaking: true)];
      sem = await pumpAt(
        tester,
        desktop,
        CallScreen(app: s.app, session: s.session, title: 'Bea'),
        reduceMotion: true,
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<LiveGlow>(find.byType(LiveGlow))
            .where((g) => g.active),
        isEmpty,
      );
      expect(tester.binding.hasScheduledFrame, isFalse);
      sem!.dispose();
    },
  );

  testWidgets(
    'the control bar hides after 4 s of mouse idle on a desktop, and comes back on a move',
    (tester) async {
      debugAssistiveOverride = false;
      addTearDown(() => debugAssistiveOverride = null);
      final s = setUpCall(
        [local(), remote('dev-bea')],
        names: [('dev-bea', 'bea')],
      );
      await pumpAt(
        tester,
        desktop,
        CallScreen(app: s.app, session: s.session, title: 'Bea'),
        semantics: false,
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(610, 410));
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.byWidgetPredicate((w) => w is AnimatedOpacity && w.opacity == 0),
        findsOneWidget,
      );
      await mouse.moveTo(const Offset(620, 420));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.byWidgetPredicate((w) => w is AnimatedOpacity && w.opacity == 1),
        findsWidgets,
      );
      // Let the last timer run out so the test ends clean.
      await tester.pump(const Duration(seconds: 5));
      await mouse.removePointer();
    },
  );

  testWidgets('the bar stays put with a screen reader on, and on a phone', (
    tester,
  ) async {
    final s = setUpCall(
      [local(), remote('dev-bea')],
      names: [('dev-bea', 'bea')],
    );
    final sem = await pumpAt(
      tester,
      desktop,
      CallScreen(app: s.app, session: s.session, title: 'Bea'),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(600, 400));
    await mouse.moveTo(const Offset(610, 410));
    await tester.pump(const Duration(seconds: 6));
    expect(
      find.byWidgetPredicate((w) => w is AnimatedOpacity && w.opacity == 0),
      findsNothing,
    );
    await mouse.removePointer();
    sem!.dispose();
  });

  testWidgets('connecting: a calm placeholder and a plain line', (
    tester,
  ) async {
    final s = setUpCall([local()], connecting: true);
    final sem = await pumpAt(
      tester,
      phone,
      CallScreen(app: s.app, session: s.session, title: 'Bea'),
    );
    expect(find.text(CallText.connecting), findsOneWidget);
    expect(find.textContaining('Waiting for others'), findsNothing);
    sem!.dispose();
  });

  testWidgets('reconnecting: "Trying to reconnect" in the header', (
    tester,
  ) async {
    final s = setUpCall(
      [local(), remote('dev-bea')],
      names: [('dev-bea', 'bea')],
    );
    s.session.reconnecting = true;
    final sem = await pumpAt(
      tester,
      phone,
      CallScreen(app: s.app, session: s.session, title: 'Bea'),
    );
    expect(find.text('Trying to reconnect'), findsOneWidget);
    sem!.dispose();
  });

  testWidgets(
    'microphone blocked: a plain card with Try again, which asks for the microphone again',
    (tester) async {
      final s = setUpCall(
        [local(), remote('dev-bea')],
        names: [('dev-bea', 'bea')],
      );
      s.session.notice = CallFailure.noMicrophone;
      final sem = await pumpAt(
        tester,
        phone,
        CallScreen(app: s.app, session: s.session, title: 'Bea'),
      );
      expect(find.text('Microphone is blocked'), findsOneWidget);
      await tester.tap(find.text('Try again'));
      await tester.pump();
      expect(s.media.log, contains('mic:true'));
      sem!.dispose();
    },
  );

  testWidgets(
    'camera blocked: a plain card with Try again, which asks for the camera again',
    (tester) async {
      final s = setUpCall(
        [local(), remote('dev-bea')],
        names: [('dev-bea', 'bea')],
      );
      s.session.notice = CallFailure.unknown;
      final sem = await pumpAt(
        tester,
        phone,
        CallScreen(app: s.app, session: s.session, title: 'Bea'),
      );
      expect(find.text('Camera is blocked'), findsOneWidget);
      await tester.tap(find.text('Try again'));
      await tester.pump();
      expect(s.media.log, contains('camera:true'));
      sem!.dispose();
    },
  );

  testWidgets('any other failure shows its plain line, with no Retry', (
    tester,
  ) async {
    final s = setUpCall(
      [local(), remote('dev-bea')],
      names: [('dev-bea', 'bea')],
    );
    s.session.notice = CallFailure.connect;
    final sem = await pumpAt(
      tester,
      phone,
      CallScreen(app: s.app, session: s.session, title: 'Bea'),
    );
    expect(find.text(CallText.errConnectHint), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    sem!.dispose();
  });

  test('the stage is chosen from the call state: connecting, alone, split, grid or shared', () {
    CallStage pick({
      bool connecting = false,
      int remote = 0,
      bool sharing = false,
    }) => callStageFor(
      connecting: connecting,
      remoteCount: remote,
      sharing: sharing,
    );
    expect(pick(connecting: true), CallStage.connecting);
    expect(pick(), CallStage.alone);
    expect(pick(remote: 1), CallStage.split);
    expect(pick(remote: 2), CallStage.grid);
    expect(pick(remote: 9), CallStage.grid);
    // A shared screen wins over everything else, including a call that is still connecting.
    expect(pick(sharing: true), CallStage.shared);
    expect(pick(connecting: true, remote: 3, sharing: true), CallStage.shared);
  });

  testWidgets('a ring can be declined on this device only', (tester) async {
    final app = YapApp(
      core: core,
      store: MemoryStore(),
      serverUrl: 'http://127.0.0.1:9',
    );
    final chat = Conversation(
      id: 'c',
      peer: 'bea',
      state: ConversationState.joined,
    );
    chat.incomingCall = IncomingCall(
      callId: callId,
      from: 'bea',
      at: DateTime.now(),
    );
    final sem = await pumpAt(
      tester,
      phone,
      Scaffold(
        body: IncomingCallBanner(app: app, conversation: chat),
      ),
    );
    expect(
      find.bySemanticsLabel(RegExp('Incoming call from bea')),
      findsOneWidget,
    );
    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    await tester.tap(find.text('Decline'));
    await tester.pump();
    expect(chat.incomingCall, isNull);
    sem!.dispose();
  });

  testWidgets(
    'the incoming card: at the bottom on a phone, at the top right on a desktop',
    (tester) async {
      for (final size in [phone, desktop]) {
        final app = YapApp(
          core: core,
          store: MemoryStore(),
          serverUrl: 'http://127.0.0.1:9',
        );
        final chat = Conversation(
          id: 'c',
          peer: 'bea',
          state: ConversationState.joined,
        );
        app.debugAddConversation(chat);
        chat.incomingCall = IncomingCall(
          callId: callId,
          from: 'bea',
          at: DateTime.now(),
        );
        final sem = await pumpAt(
          tester,
          size,
          CallsOverlay(
            app: app,
            child: const Scaffold(body: Text('the app')),
          ),
        );
        final card = tester.getRect(find.text('Incoming call from bea'));
        if (size == phone) {
          expect(card.bottom, greaterThan(size.height * 0.5));
        } else {
          expect(card.top, lessThan(200));
          expect(card.right, greaterThan(size.width * 0.6));
          // The app under the card stays visible: the card covers only its own corner.
          expect(find.text('the app'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        sem!.dispose();
      }
    },
  );

  testWidgets(
    'the ringing avatar pulses, and stands still with reduced motion',
    (tester) async {
      final app = YapApp(
        core: core,
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:9',
      );
      final chat = Conversation(
        id: 'c',
        peer: 'bea',
        state: ConversationState.joined,
      );
      chat.incomingCall = IncomingCall(
        callId: callId,
        from: 'bea',
        at: DateTime.now(),
      );
      var sem = await pumpAt(
        tester,
        phone,
        Scaffold(
          body: IncomingCallBanner(app: app, conversation: chat),
        ),
      );
      expect(tester.binding.hasScheduledFrame, isTrue);
      sem!.dispose();

      sem = await pumpAt(
        tester,
        phone,
        Scaffold(
          body: IncomingCallBanner(app: app, conversation: chat),
        ),
        reduceMotion: true,
      );
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
      sem!.dispose();
    },
  );

  testWidgets('the ring shows over the app, from any screen, when it arrives', (
    tester,
  ) async {
    final app = YapApp(
      core: core,
      store: MemoryStore(),
      serverUrl: 'http://127.0.0.1:9',
    );
    final chat = Conversation(
      id: 'c',
      peer: 'bea',
      state: ConversationState.joined,
    );
    app.debugAddConversation(chat);
    final sem = await pumpAt(
      tester,
      phone,
      CallsOverlay(
        app: app,
        child: const Scaffold(body: Text('the app')),
      ),
    );
    expect(find.bySemanticsLabel(RegExp('Incoming call from')), findsNothing);
    chat.incomingCall = IncomingCall(
      callId: callId,
      from: 'bea',
      at: DateTime.now(),
    );
    app.notifyListeners();
    await tester.pump();
    expect(
      find.bySemanticsLabel(RegExp('Incoming call from bea')),
      findsOneWidget,
    );
    sem!.dispose();
  });

  testWidgets(
    'the ring shows when the overlay sits in MaterialApp.builder, as the app mounts it',
    (tester) async {
      final app = YapApp(
        core: core,
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:9',
      );
      final chat = Conversation(
        id: 'c',
        peer: 'bea',
        state: ConversationState.joined,
      );
      app.debugAddConversation(chat);
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = phone;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: yapTheme(Brightness.light),
          builder: (context, child) => CallsOverlay(app: app, child: child!),
          home: const Scaffold(body: Text('the app')),
        ),
      );
      chat.incomingCall = IncomingCall(
        callId: callId,
        from: 'bea',
        at: DateTime.now(),
      );
      app.notifyListeners();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.bySemanticsLabel(RegExp('Incoming call from bea')),
        findsOneWidget,
      );
      semantics.dispose();
    },
  );

  test('the grid: one or two people split, three or four in two columns, five or more in three', () {
    expect(callGridColumns(1, wide: false), 1);
    expect(callGridColumns(2, wide: false), 1);
    expect(callGridColumns(2, wide: true), 2);
    expect(callGridColumns(3, wide: false), 2);
    expect(callGridColumns(4, wide: true), 2);
    expect(callGridColumns(5, wide: false), 3);
    expect(callGridColumns(10, wide: true), 3);
  });
}
