// Writes the call screens as PNGs for the design docs. Off unless YAP_WRITE_SHOTS=1 is set, so the
// normal test run never rewrites docs/img. Fonts are loaded from the bundle so the text is real.
// Run: YAP_WRITE_SHOTS=1 flutter test test/call_shots_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/calls/call_media.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/call_session.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/call/call_screen.dart';
import 'package:yappitron/src/ui/call/incoming_call.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

import 'calls_fakes.dart';

const _outDir = '../docs/img/design-v3';
const _callId = 'AAAAAAAAAAAAAAAAAAAAAA';

Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final bytes = File(f).readAsBytesSync();
      loader.addFont(
        Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)),
      );
    }
    await loader.load();
  }

  await load('Figtree', [
    'assets/fonts/Figtree-Regular.ttf',
    'assets/fonts/Figtree-Medium.ttf',
    'assets/fonts/Figtree-SemiBold.ttf',
    'assets/fonts/Figtree-Bold.ttf',
  ]);
  final icons =
      '${Platform.environment['HOME']}/dev/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
  if (File(icons).existsSync()) {
    await load('MaterialIcons', [icons]);
  }
}

void main() {
  final write = Platform.environment['YAP_WRITE_SHOTS'] == '1';
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
    await _loadFonts();
  });

  ChatMessage hello(String dev, String who) => ChatMessage(
    seq: 1,
    mine: false,
    time: DateTime.now(),
    text: '',
    sender: who,
    ctl: 'call',
    data: {'id': _callId, 'e': 'hello', 'dev': dev},
  );

  Future<void> shoot(
    WidgetTester tester,
    Size size,
    Brightness brightness,
    String name,
    Widget child,
  ) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const key = ValueKey('shot');
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: yapTheme(brightness),
        home: RepaintBoundary(key: key, child: child),
      ),
    );
    // Live things loop (the speaking glow), so settle by time, not by waiting for no frames.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(_outDir).createSync(recursive: true);
      File('$_outDir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  ({YapApp app, CallSession session}) callOf(
    int people, {
    bool speakingOne = false,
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
    final names = [
      'maya',
      'jon',
      'ines',
      'sam',
      'lee',
      'ada',
      'tomas',
      'kai',
      'noor',
    ];
    final peers = <CallPeer>[
      CallPeer(identity: 'me', isLocal: true, micOn: true),
    ];
    for (var i = 0; i < people - 1; i++) {
      app.callsOnControl(chat, hello('dev-$i', names[i]), live: true);
      peers.add(
        CallPeer(
          identity: 'dev-$i',
          isLocal: false,
          micOn: i % 3 != 2,
          speaking: speakingOne && i == 1,
        ),
      );
    }
    final media = FakeCallMedia()..peerList = peers;
    final session =
        CallSession(
            conversationId: 'c',
            callId: _callId,
            callIdBytes: Uint8List(16),
            groupId: Uint8List(16),
            startedByMe: true,
            media: media,
          )
          ..state = CallState.connected
          ..mic = true;
    app.calls.session = session;
    return (app: app, session: session);
  }

  for (final brightness in [Brightness.light, Brightness.dark]) {
    final mode = brightness.name;
    testWidgets('call shots, phone, 4 people, $mode', skip: !write, (
      tester,
    ) async {
      final s = callOf(4, speakingOne: true);
      await shoot(
        tester,
        const Size(390, 844),
        brightness,
        'call-phone-4-$mode',
        CallScreen(app: s.app, session: s.session, title: 'Friends'),
      );
    });
    testWidgets('call shots, phone, 2 people, $mode', skip: !write, (
      tester,
    ) async {
      final s = callOf(2);
      await shoot(
        tester,
        const Size(390, 844),
        brightness,
        'call-phone-2-$mode',
        CallScreen(app: s.app, session: s.session, title: 'Bea'),
      );
    });
    testWidgets('call shots, desktop, 10 people, $mode', skip: !write, (
      tester,
    ) async {
      final s = callOf(10, speakingOne: true);
      await shoot(
        tester,
        const Size(1280, 800),
        brightness,
        'call-desktop-10-$mode',
        CallScreen(app: s.app, session: s.session, title: 'Friends'),
      );
    });
    testWidgets('incoming shots, phone and desktop, $mode', skip: !write, (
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
      chat.incomingCall = IncomingCall(
        callId: _callId,
        from: 'bea',
        at: DateTime.now(),
      );
      await shoot(
        tester,
        const Size(390, 844),
        brightness,
        'incoming-phone-$mode',
        Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: IncomingCallBanner(app: app, conversation: chat),
            ),
          ),
        ),
      );
      await shoot(
        tester,
        const Size(1280, 800),
        brightness,
        'incoming-desktop-$mode',
        Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: incomingCardWidth,
                child: IncomingCallBanner(app: app, conversation: chat),
              ),
            ),
          ),
        ),
      );
    });
  }
}
