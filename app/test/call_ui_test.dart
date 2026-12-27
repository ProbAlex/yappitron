// The call UI at phone (390x844) and desktop (1280x800) sizes, at the largest text scale and with
// reduced motion: the layouts (one, two, four and ten people), the self view, the speaking ring,
// the control states and their taps, the auto-hide of the bar, the permission and connection
// states, and the incoming card (bottom on a phone, top right on a desktop).

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/calls/call_keys.dart';
import 'package:yappitron/src/calls/call_media.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/call_session.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/call/call_buttons.dart';
import 'package:yappitron/src/ui/call/call_screen.dart';
import 'package:yappitron/src/ui/call/calls_overlay.dart';
import 'package:yappitron/src/ui/call/incoming_call.dart';
import 'package:yappitron/src/ui/chat/chat_header.dart';
import 'package:yappitron/src/ui/strings/calls.dart';
import 'package:yappitron/src/ui/theme/live_glow.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

import 'calls_fakes.dart';
import 'ui_test_harness.dart' show largeText;

const phone = Size(390, 844);
const desktop = Size(1280, 800);

/// A fake WebRTC stream/track pair enough to build a [lk.RemoteVideoTrack] in widget tests.
class _FakeMediaStreamTrack implements rtc.MediaStreamTrack {
  _FakeMediaStreamTrack(this.id);
  @override
  final String? id;
  @override
  String? get kind => 'video';
  @override
  String? get label => 'fake video';
  @override
  bool get enabled => true;
  @override
  set enabled(bool _) {}
  @override
  bool? get muted => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeMediaStream implements rtc.MediaStream {
  _FakeMediaStream(this.id);
  @override
  final String id;
  @override
  String get ownerTag => 'test';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

lk.VideoTrack fakeVideo(String trackId) => lk.RemoteVideoTrack(
  lk.TrackSource.camera,
  _FakeMediaStream('stream-$trackId'),
  _FakeMediaStreamTrack(trackId),
);

class _JoinApi implements ApiClient {
  _JoinApi(this.activeCallId);
  String? activeCallId;
  bool activeFails = false;
  int activeStatus = 502;
  String activeError = 'calls service unavailable';
  int activeCalls = 0;
  bool callsConfigFails = false;
  int callsConfigCalls = 0;
  final List<String> tokens = [];
  final List<Uint8List> posted = [];

  @override
  Uri get base => Uri.parse('https://yap.test');
  @override
  String? token;

  @override
  Future<String?> callActive(String conversationId) async {
    activeCalls++;
    if (activeFails) throw ApiException(activeStatus, activeError);
    return activeCallId;
  }

  @override
  Future<Map<String, dynamic>> callsConfig() async {
    callsConfigCalls++;
    if (callsConfigFails) throw ApiException(0, 'offline');
    return {'enabled': true, 'max_participants': 10};
  }

  @override
  Future<({String token, String url})> callToken(String conversationId, String callId, {bool video = false}) async {
    tokens.add(callId);
    return (token: 'fake-token', url: '/');
  }

  @override
  Future<void> cancelCall(String conversationId, String callId) async {}

  @override
  Future<int> postMessage(String id, int kind, Uint8List data, {bool notify = false, int? baseSeq}) async {
    posted.add(data);
    return posted.length;
  }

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
          final isPhone = entry.key == 'phone';
          debugDefaultTargetPlatformOverride = isPhone
              ? TargetPlatform.android
              : TargetPlatform.linux;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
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
            if (isPhone) 'Turn on speaker',
            'Share screen',
            'Leave call',
          ]) {
            expect(find.bySemanticsLabel(label), findsWidgets, reason: label);
          }
          // Every control is a 48 dp target at least: mic, camera, (speaker on mobile,) screen share and leave.
          final targets = find.byWidgetPredicate(
            (w) =>
                w is SizedBox &&
                w.width == YapSpace.tapTarget &&
                w.height == YapSpace.tapTarget,
          );
          expect(targets, findsNWidgets(isPhone ? 5 : 4));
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
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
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

  testWidgets(
    'stage changes keep the same local tile and video renderer state',
    (tester) async {
      var textureId = 0;
      const methodChannel = MethodChannel('FlutterWebRTC.Method');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(methodChannel, (call) async {
        if (call.method == 'createVideoRenderer') {
          return {'textureId': ++textureId};
        }
        return null;
      });
      for (var i = 1; i <= 32; i++) {
        messenger.setMockMethodCallHandler(
          MethodChannel('FlutterWebRTC/Texture$i'),
          (call) async => null,
        );
      }
      addTearDown(() {
        messenger.setMockMethodCallHandler(methodChannel, null);
        for (var i = 1; i <= 32; i++) {
          messenger.setMockMethodCallHandler(
            MethodChannel('FlutterWebRTC/Texture$i'),
            null,
          );
        }
      });

      final localVideo = fakeVideo('local-cam-1');
      final remoteVideo = fakeVideo('bea-cam-1');
      final remoteVideo2 = fakeVideo('bea-cam-2');
      final remoteScreen = fakeVideo('bea-screen-1');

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
      app.callsOnControl(chat, hello('dev-bea', 'bea', callId), live: true);
      final media = FakeCallMedia()
        ..peerList = [
          CallPeer(identity: 'me-device', isLocal: true, camera: localVideo),
        ];
      final session = CallSession(
        conversationId: 'c',
        callId: callId,
        callIdBytes: Uint8List(16),
        groupId: Uint8List(16),
        startedByMe: true,
        media: media,
      )..state = CallState.connected;
      app.calls.session = session;

      final sem = await pumpAt(
        tester,
        desktop,
        ListenableBuilder(
          listenable: app,
          builder: (context, _) =>
              CallScreen(app: app, session: session, title: 'Bea'),
        ),
      );
      await tester.pump();

      const localKey = ValueKey('local:me-device:camera');
      Finder videoIn(Finder tile) =>
          find.descendant(of: tile, matching: find.byType(lk.VideoTrackRenderer));

      final localTile = find.byKey(localKey);
      expect(localTile, findsOneWidget);
      expect(videoIn(localTile), findsOneWidget);
      final localElement = tester.element(localTile);
      final localVideoElement = tester.element(videoIn(localTile));
      final localVideoState = tester.state(videoIn(localTile));
      void expectLocalPreserved() {
        expect(tester.element(localTile), same(localElement));
        expect(tester.element(videoIn(localTile)), same(localVideoElement));
        expect(tester.state(videoIn(localTile)), same(localVideoState));
      }

      // Alone -> split: adding a remote participant moves the local tile to half the stage.
      media.peerList = [
        CallPeer(identity: 'me-device', isLocal: true, camera: localVideo),
        CallPeer(
          identity: 'dev-bea',
          isLocal: false,
          micOn: true,
          camera: remoteVideo,
        ),
      ];
      app.notifyListeners();
      await tester.pump();
      expectLocalPreserved();

      const remoteKey = ValueKey('remote:dev-bea:camera');
      final remoteTile = find.byKey(remoteKey);
      final remoteElement = tester.element(remoteTile);
      final remoteVideoState = tester.state(videoIn(remoteTile));

      // Split -> grid: more remotes put the local tile in the floating corner.
      media.peerList = [
        CallPeer(identity: 'me-device', isLocal: true, camera: localVideo),
        CallPeer(
          identity: 'dev-bea',
          isLocal: false,
          micOn: true,
          camera: remoteVideo,
        ),
        CallPeer(identity: 'dev-2', isLocal: false, micOn: true),
        CallPeer(identity: 'dev-3', isLocal: false, micOn: false),
      ];
      app.notifyListeners();
      await tester.pump();
      expectLocalPreserved();
      expect(tester.element(remoteTile), same(remoteElement));
      expect(tester.state(videoIn(remoteTile)), same(remoteVideoState));

      // A new camera capture on the same track keeps the renderer state.
      media.peerList = [
        CallPeer(identity: 'me-device', isLocal: true, camera: localVideo),
        CallPeer(
          identity: 'dev-bea',
          isLocal: false,
          micOn: true,
          camera: remoteVideo2,
        ),
        CallPeer(identity: 'dev-2', isLocal: false, micOn: true),
        CallPeer(identity: 'dev-3', isLocal: false, micOn: false),
      ];
      app.notifyListeners();
      await tester.pump();
      expectLocalPreserved();
      expect(tester.element(remoteTile), same(remoteElement));
      expect(tester.state(videoIn(remoteTile)), same(remoteVideoState));
      expect(
        tester.widget<lk.VideoTrackRenderer>(videoIn(remoteTile)).track,
        same(remoteVideo2),
      );

      // Grid -> shared screen: the local tile moves into the strip.
      media.peerList = [
        CallPeer(identity: 'me-device', isLocal: true, camera: localVideo),
        CallPeer(
          identity: 'dev-bea',
          isLocal: false,
          micOn: true,
          camera: remoteVideo2,
          screen: remoteScreen,
        ),
        CallPeer(identity: 'dev-2', isLocal: false, micOn: true),
        CallPeer(identity: 'dev-3', isLocal: false, micOn: false),
      ];
      app.notifyListeners();
      await tester.pump();
      expectLocalPreserved();
      expect(find.byKey(const ValueKey('remote:dev-bea:screen')), findsOneWidget);

      // Shared screen ends: local and remote cameras are back in the grid.
      media.peerList = [
        CallPeer(identity: 'me-device', isLocal: true, camera: localVideo),
        CallPeer(
          identity: 'dev-bea',
          isLocal: false,
          micOn: true,
          camera: remoteVideo2,
        ),
        CallPeer(identity: 'dev-2', isLocal: false, micOn: true),
        CallPeer(identity: 'dev-3', isLocal: false, micOn: false),
      ];
      app.notifyListeners();
      await tester.pump();
      expectLocalPreserved();

      // Back to alone.
      media.peerList = [
        CallPeer(identity: 'me-device', isLocal: true, camera: localVideo),
      ];
      app.notifyListeners();
      await tester.pump();
      expectLocalPreserved();

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      sem!.dispose();
      app.dispose();
    },
  );

  testWidgets(
    'an ongoing call shows Join call in the chat header and tapping joins that call',
    (tester) async {
      const convId = '00000000-0000-4000-8000-0000000000e1';
      final gid = uuidBytes(convId);
      final device = core.deviceNew('ui/join');
      core.convCreate(device, gid);
      final api = _JoinApi(callId);
      final app = YapApp(
        core: core,
        store: MemoryStore(),
        serverUrl: 'https://yap.test',
      );
      app.api = api;
      app.username = 'alice';
      app.debugSetDevice(device);
      app.debugSetLocalKey(
        Uint8List.fromList(List.generate(32, (i) => i + 5)),
      );
      final chat = Conversation(
        id: convId,
        peer: 'bea',
        state: ConversationState.joined,
      );
      app.debugAddConversation(chat);
      app.calls.enabled = true;
      app.calls.ongoingByChat[convId] = OngoingCall(
        callId: callId,
        updatedAt: DateTime.now(),
      );
      app.calls.mediaFactory = () => FakeCallMedia();

      final sem = await pumpAt(
        tester,
        phone,
        Scaffold(
          body: Center(
            child: CallHeaderActions(app: app, conversation: chat),
          ),
        ),
      );
      await tester.pump();
      expect(find.bySemanticsLabel('Join call'), findsOneWidget);
      expect(find.byTooltip(CallText.voiceCall), findsNothing);
      expect(find.byTooltip(CallText.videoCall), findsNothing);

      await tester.tap(find.bySemanticsLabel('Join call'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(api.tokens, [callId]);
      expect(app.activeCall?.callId, callId);
      expect(app.activeCall?.camera, isFalse);
      await tester.pumpWidget(const SizedBox());
      sem!.dispose();
      app.dispose();
    },
  );

  for (final size in [phone, desktop]) {
    testWidgets(
      'the chat header fits Join call at 200% text at ${size.width.toInt()} width',
      (tester) async {
        final api = _JoinApi(callId);
        final app = YapApp(
          core: core,
          store: MemoryStore(),
          serverUrl: 'https://yap.test',
        );
        app.api = api;
        app.username = 'alice';
        app.calls.enabled = true;
        final chat = Conversation(
          id: 'c',
          peer: 'bea',
          state: ConversationState.joined,
        );
        app.debugAddConversation(chat);
        app.calls.ongoingByChat[chat.id] = OngoingCall(
          callId: callId,
          updatedAt: DateTime.now(),
        );
        final sem = await pumpAt(
          tester,
          size,
          Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: ChatHeader(
                app: app,
                conversation: chat,
                embedded: false,
                typers: const [],
              ),
            ),
          ),
          scale: 2,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.bySemanticsLabel('Join call'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        sem!.dispose();
        app.dispose();
      },
    );
  }

  final secondCallId = encodeCallId(
    Uint8List.fromList(List.generate(16, (i) => 70 + i)),
  );

  ({YapApp app, Conversation chat}) joinHarness(
    String label,
    String convId,
    _JoinApi api, {
    String? cachedCallId,
  }) {
    final gid = uuidBytes(convId);
    final device = core.deviceNew('ui/$label');
    core.convCreate(device, gid);
    final app = YapApp(
      core: core,
      store: MemoryStore(),
      serverUrl: 'https://yap.test',
    );
    app.api = api;
    app.username = 'alice';
    app.debugSetDevice(device);
    app.debugSetLocalKey(
      Uint8List.fromList(List.generate(32, (i) => i + 5)),
    );
    final chat = Conversation(
      id: convId,
      peer: 'bea',
      state: ConversationState.joined,
    );
    app.debugAddConversation(chat);
    app.calls.enabled = true;
    if (cachedCallId != null) {
      app.calls.ongoingByChat[convId] = OngoingCall(
        callId: cachedCallId,
        updatedAt: DateTime.now(),
      );
    }
    app.calls.mediaFactory = () => FakeCallMedia();
    return (app: app, chat: chat);
  }

  Future<void> pumpHeader(
    WidgetTester tester,
    YapApp app,
    Conversation chat,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: yapTheme(Brightness.light),
        home: Scaffold(
          body: Center(
            child: CallHeaderActions(app: app, conversation: chat),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'an ended cached call shows This call has ended and clears the stale Join call',
    (tester) async {
      const convId = '00000000-0000-4000-8000-0000000000e2';
      final api = _JoinApi(callId);
      final h = joinHarness('join-ended', convId, api, cachedCallId: callId);
      await pumpHeader(tester, h.app, h.chat);
      expect(find.bySemanticsLabel('Join call'), findsOneWidget);

      api.activeCallId = null;
      await tester.tap(find.bySemanticsLabel('Join call'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text(CallText.errCallEnded), findsOneWidget);
      expect(api.tokens, isEmpty);
      expect(h.app.activeCall, isNull);
      expect(h.app.ongoingCallFor(convId), isNull);
      expect(find.bySemanticsLabel('Join call'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox());
      h.app.dispose();
    },
  );

  testWidgets(
    'Join call joins the call id the server reports instead of a stale cached id',
    (tester) async {
      const convId = '00000000-0000-4000-8000-0000000000e3';
      final api = _JoinApi(callId);
      final h = joinHarness('join-other', convId, api, cachedCallId: callId);
      await pumpHeader(tester, h.app, h.chat);
      expect(find.bySemanticsLabel('Join call'), findsOneWidget);

      api.activeCallId = secondCallId;
      await tester.tap(find.bySemanticsLabel('Join call'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(api.tokens, [secondCallId]);
      expect(h.app.activeCall?.callId, secondCallId);
      expect(h.app.ongoingCallFor(convId)?.callId, secondCallId);
      expect(find.text(CallText.errCallEnded), findsNothing);
      await tester.pumpWidget(const SizedBox());
      h.app.dispose();
    },
  );

  testWidgets(
    'Join call refuses a cached call when the active lookup fails',
    (tester) async {
      const convId = '00000000-0000-4000-8000-0000000000e4';
      final api = _JoinApi(callId);
      final h = joinHarness('join-failed', convId, api, cachedCallId: callId);
      await pumpHeader(tester, h.app, h.chat);
      expect(find.bySemanticsLabel('Join call'), findsOneWidget);

      api.activeFails = true;
      await tester.tap(find.bySemanticsLabel('Join call'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text(CallText.errCheckCall), findsOneWidget);
      expect(api.tokens, isEmpty);
      expect(h.app.activeCall, isNull);
      expect(h.app.calls.activeCallLookupFailed, contains(convId));
      expect(h.app.ongoingCallFor(convId)?.callId, callId);
      expect(find.bySemanticsLabel('Join call'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox());
      h.app.dispose();
    },
  );

  testWidgets(
    'CallHeaderActions polls only while foreground and on the current route',
    (tester) async {
      const convId = '00000000-0000-4000-8000-0000000000e5';
      final api = _JoinApi(null);
      final h = joinHarness('poll-visible', convId, api);
      var now = DateTime(2026, 12, 24, 12);
      h.app.clock = () => now;
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          theme: yapTheme(Brightness.light),
          home: Scaffold(
            body: Center(
              child: CallHeaderActions(app: h.app, conversation: h.chat),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(api.activeCalls, 1);

      now = now.add(const Duration(seconds: 30));
      await tester.pump(const Duration(seconds: 30));
      await tester.pump();
      expect(api.activeCalls, 2);

      // Backgrounded: the timer stops.
      h.app.foreground = false;
      h.app.notifyListeners();
      await tester.pump();
      now = now.add(const Duration(seconds: 60));
      await tester.pump(const Duration(seconds: 60));
      await tester.pump();
      expect(api.activeCalls, 2);

      // Foreground again: it resumes and refreshes at once.
      h.app.foreground = true;
      h.app.notifyListeners();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      expect(api.activeCalls, 3);
      now = now.add(const Duration(seconds: 30));
      await tester.pump(const Duration(seconds: 30));
      await tester.pump();
      expect(api.activeCalls, 4);

      // A covering route stops polling; popping it resumes.
      unawaited(
        nav.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('other'))),
        ),
      );
      await tester.pumpAndSettle();
      now = now.add(const Duration(seconds: 60));
      await tester.pump(const Duration(seconds: 60));
      await tester.pump();
      expect(api.activeCalls, 4);

      nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(api.activeCalls, 5);
      await tester.pumpWidget(const SizedBox());
      h.app.dispose();
    },
  );

  testWidgets(
    'CallHeaderActions retries calls config after an offline failure with backoff',
    (tester) async {
      const convId = '00000000-0000-4000-8000-0000000000e6';
      final api = _JoinApi(null)..callsConfigFails = true;
      final h = joinHarness('config-retry', convId, api);
      h.app.calls.enabled = null;
      var now = DateTime(2026, 12, 24, 12);
      h.app.clock = () => now;
      await pumpHeader(tester, h.app, h.chat);
      await tester.pump();
      expect(api.callsConfigCalls, 1);
      expect(h.app.calls.enabled, isNull);
      expect(find.byTooltip(CallText.videoCall), findsNothing);

      // Still inside the backoff window: an app change does not hammer the server.
      await h.app.loadCallsConfig();
      expect(api.callsConfigCalls, 1);

      now = now.add(const Duration(seconds: 2));
      api.callsConfigFails = false;
      h.app.notifyListeners();
      await tester.pump();
      await tester.pump();
      expect(api.callsConfigCalls, 2);
      expect(h.app.calls.enabled, isTrue);
      expect(find.byTooltip(CallText.videoCall), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      h.app.dispose();
    },
  );

  testWidgets(
    'auto-hide is desktop only: an Android phone-sized platform keeps the controls visible',
    (tester) async {
      debugAssistiveOverride = false;
      addTearDown(() => debugAssistiveOverride = null);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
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
      await tester.pump(const Duration(seconds: 6));
      expect(
        find.byWidgetPredicate((w) => w is AnimatedOpacity && w.opacity == 0),
        findsNothing,
      );
      await mouse.removePointer();
    },
  );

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

  testWidgets('IncomingCallBanner shows Video call and preserves video: true when accepting', (tester) async {
    const convId = '00000000-0000-4000-8000-0000000000e9';
    final api = _JoinApi(callId);
    final h = joinHarness('incoming-video', convId, api);
    h.chat.incomingCall = IncomingCall(
      callId: callId,
      from: 'bea',
      at: DateTime.now(),
      video: true,
    );
    final sem = await pumpAt(
      tester,
      phone,
      Scaffold(
        body: IncomingCallBanner(app: h.app, conversation: h.chat),
      ),
    );
    expect(find.text('Incoming call from bea'), findsOneWidget);
    expect(find.text(CallText.videoCallTitle), findsOneWidget);

    await tester.tap(find.text(CallText.accept));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(h.app.activeCall?.callId, callId);
    expect(h.app.activeCall?.video, isTrue);
    expect(h.app.activeCall?.camera, isTrue);
    await tester.pumpWidget(const SizedBox());
    sem!.dispose();
    h.app.dispose();
  });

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
