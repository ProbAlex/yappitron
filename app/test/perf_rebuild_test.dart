// Performance regressions: scoped root notifications, typing coalescing, static glow
// geometry and touch-platform glass fallback. Run with:
//   flutter test test/perf_rebuild_test.dart
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/api/api_client.dart' show b64e;
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings.dart';
import 'package:yappitron/src/ui/app.dart';
import 'package:yappitron/src/ui/chat/chat_timeline.dart';
import 'package:yappitron/src/ui/chat/message_bubble.dart';
import 'package:yappitron/src/ui/chat/message_list.dart';
import 'package:yappitron/src/ui/theme/glass_bar.dart';
import 'package:yappitron/src/ui/theme/live_glow.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

late YapCore _core;

class _Harness {
  _Harness({
    required this.app,
    required this.convId,
    required this.gid,
    required this.bob,
    required this.dispose,
  });

  final YapApp app;
  final String convId;
  final Uint8List gid;
  final int bob;
  final void Function() dispose;
}

_Harness _harness() {
  final me = _core.deviceNew('me/phone');
  final bob = _core.deviceNew('bob/web');
  final convId = newUuid();
  final gid = uuidBytes(convId);
  _core.convCreate(me, gid);
  final added = _core.convAddMembers(me, gid, [_core.keyPackage(bob)]);
  _core.convJoin(bob, added.welcome);

  final c = Conversation(
    id: convId,
    peer: 'bob',
    state: ConversationState.joined,
    kind: 'dm',
  );
  final app = YapApp(
    core: _core,
    store: MemoryStore(),
    serverUrl: 'http://127.0.0.1:9',
  );
  app.debugSetDevice(me);
  app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 1)));
  app.username = 'me';
  app.debugAddConversation(c);

  var disposed = false;
  void dispose() {
    if (disposed) return;
    disposed = true;
    app.dispose();
    _core.deviceFree(me);
    _core.deviceFree(bob);
  }

  return _Harness(
    app: app,
    convId: convId,
    gid: gid,
    bob: bob,
    dispose: dispose,
  );
}

String _typingFrame(_Harness h, int seq, String text) =>
    b64e(_core.typingSeal(h.bob, h.gid, seq, text));

Future<void> _pumpWidget(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(390, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: yapThemeFor(Brightness.light, 'tidepool'),
      home: Scaffold(body: Center(child: child)),
    ),
  );
}

BoxShadow _glowShadow(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find
        .descendant(
          of: find.byType(LiveGlow),
          matching: find.byType(DecoratedBox),
        )
        .first,
  );
  final decoration = box.decoration as BoxDecoration;
  return decoration.boxShadow!.single;
}

void main() {
  setUpAll(() async {
    _core = YapCore(await openBackend());
  });

  group('root notifier', () {
    testWidgets(
      'ignores messages and typing, fires for root settings and phase',
      (tester) async {
        final h = _harness();
        try {
          final app = h.app;
          var rootChanges = 0;
          void onRoot() => rootChanges++;
          app.rootChanges.addListener(onRoot);

          final c = app.conversation(h.convId)!;
          c.addMessage(
            ChatMessage(
              seq: 1,
              mine: false,
              time: DateTime(2026, 12, 17, 9),
              text: 'hello',
              sender: 'bob',
            ),
          );
          app.notifyListeners();
          expect(rootChanges, 0);

          app.debugHandleTyping(h.convId, _typingFrame(h, 1, 'hel'));
          expect(rootChanges, 0);
          await tester.pump(const Duration(milliseconds: 120));
          expect(rootChanges, 0);
          expect(c.liveDraft, 'hel');

          app.settings.typingMode = TypingMode.off;
          app.notifyListeners();
          expect(rootChanges, 0, reason: 'typing mode is not read by the root');

          app.settings.theme = ThemePreference.dark;
          app.notifyListeners();
          expect(rootChanges, 1);

          // Notifying again without a root-relevant change does not fire it.
          app.notifyListeners();
          expect(rootChanges, 1);

          for (final change in <void Function()>[
            () => app.settings.accent = 'dusk',
            () => app.settings.textScale = 1.3,
            () => app.settings.reduceMotion = true,
            () => app.settings.haptics = false,
          ]) {
            change();
            app.notifyListeners();
          }
          expect(rootChanges, 5);

          app.phase = Phase.signedIn;
          app.notifyListeners();
          expect(rootChanges, 6);
        } finally {
          h.dispose();
        }
      },
    );

    testWidgets('YapRoot rebuilds on root changes, not ordinary notifications', (
      tester,
    ) async {
      final h = _harness();
      try {
        final app = h.app;
        await tester.pumpWidget(YapRoot(app: app));
        final before = tester.widget<MaterialApp>(find.byType(MaterialApp));

        app.notifyListeners();
        await tester.pump();
        expect(
          identical(
            tester.widget<MaterialApp>(find.byType(MaterialApp)),
            before,
          ),
          isTrue,
        );

        app.settings.theme = ThemePreference.dark;
        app.notifyListeners();
        await tester.pump();
        final after = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(identical(after, before), isFalse);
        expect(after.themeMode, ThemeMode.dark);

        await tester.pumpWidget(const SizedBox());
      } finally {
        h.dispose();
      }
    });
  });

  group('typing notifications', () {
    testWidgets('coalesce a burst and still deliver the final preview', (
      tester,
    ) async {
      final h = _harness();
      try {
        final app = h.app;
        var notifications = 0;
        app.addListener(() => notifications++);

        for (var i = 1; i <= 30; i++) {
          app.debugHandleTyping(h.convId, _typingFrame(h, i, 'draft $i'));
        }
        expect(notifications, 1, reason: 'leading notification');
        expect(app.conversation(h.convId)!.liveDraft, 'draft 30');

        await tester.pump(const Duration(milliseconds: 90));
        expect(notifications, 2, reason: 'one trailing notification');
        expect(app.conversation(h.convId)!.liveDraft, 'draft 30');

        await tester.pump(const Duration(milliseconds: 300));
        expect(notifications, 2, reason: 'nothing more after the burst');

        // User-triggered changes stay immediate.
        app.recoveryKeyShown();
        expect(notifications, 3);
      } finally {
        h.dispose();
      }
    });
  });

  group('LiveGlow', () {
    testWidgets('animates opacity with static shadow geometry', (tester) async {
      await _pumpWidget(
        tester,
        const LiveGlow(active: true, child: SizedBox(width: 40, height: 40)),
      );
      final fadeFinder = find.descendant(
        of: find.byType(LiveGlow),
        matching: find.byType(FadeTransition),
      );
      expect(fadeFinder, findsOneWidget);
      final first = _glowShadow(tester);
      final opacities = <double>{
        tester.widget<FadeTransition>(fadeFinder).opacity.value,
      };
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 120));
        final next = _glowShadow(tester);
        expect(next.blurRadius, first.blurRadius);
        expect(next.spreadRadius, first.spreadRadius);
        expect(next.offset, first.offset);
        expect(
          next.color,
          first.color,
          reason: 'static shadow color avoids per-frame blur re-rasterization',
        );
        opacities.add(tester.widget<FadeTransition>(fadeFinder).opacity.value);
      }
      expect(
        opacities.length,
        greaterThan(1),
        reason: 'FadeTransition opacity still breathes',
      );

      await _pumpWidget(
        tester,
        const LiveGlow(active: false, child: SizedBox(width: 40, height: 40)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(fadeFinder, findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });

  group('GlassBar', () {
    testWidgets('uses a solid surface on a touch platform', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      GlassBar.blurEnabled = true;
      addTearDown(() => GlassBar.blurEnabled = true);

      await _pumpWidget(
        tester,
        Builder(
          builder: (context) {
            expect(GlassBar.blurAllowed(context), isFalse);
            return const GlassBar(child: Text('Chats'));
          },
        ),
      );
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('Chats'), findsOneWidget);
      final box = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byType(GlassBar),
          matching: find.byType(DecoratedBox),
        ),
      );
      final decoration = box.decoration as BoxDecoration;
      final colors = tester.element(find.byType(GlassBar)).yap;
      expect(decoration.color, colors.surface);
      expect(decoration.color!.a, 1);
    });
  });

  group('ChatMessageList', () {
    testWidgets(
      'rows are repaint-isolated and an existing row keeps its element when the list rebuilds',
      (tester) async {
        final h = _harness();
        try {
          final c = h.app.conversation(h.convId)!;
          ChatMessage msg(int seq, String text) => ChatMessage(
            seq: seq,
            mine: false,
            time: DateTime(2026, 12, 17, 9, 0, seq),
            text: text,
            sender: 'bob',
          );
          final m1 = msg(1, 'first');
          final m2 = msg(2, 'second');
          final controller = ScrollController();
          addTearDown(controller.dispose);
          List<TimelineEntry> entries(List<ChatMessage> ms) => buildTimeline(
            visible: ms,
            isGroup: false,
            firstUnread: null,
            unread: 0,
            typers: const [],
            failed: const [],
            dayLabel: (_) => 'Today',
          );
          Widget list(List<ChatMessage> ms) => ChatMessageList(
            app: h.app,
            conversation: c,
            controller: controller,
            entries: entries(ms),
            topPadding: 0,
            highlightSeq: null,
            enterSeqs: const {},
            crossfadeSeqs: const {},
            replyTarget: (_) => null,
            onRetry: (_) {},
          );

          await _pumpWidget(tester, list([m1, m2]));
          final firstFinder = find.byWidgetPredicate(
            (w) => w is MessageRow && w.entry.message.seq == 1,
          );
          expect(firstFinder, findsOneWidget);
          final firstElement = tester.element(firstFinder);
          final rows = find
              .descendant(
                of: find.byType(ChatMessageList),
                matching: find.byType(MessageRow),
              )
              .evaluate()
              .toList();
          expect(rows, isNotEmpty);
          for (final element in rows) {
            var bounded = false;
            element.visitAncestorElements((ancestor) {
              if (ancestor.widget is RepaintBoundary) {
                bounded = true;
                return false;
              }
              return true;
            });
            expect(
              bounded,
              isTrue,
              reason: 'each chat row sits in its own RepaintBoundary',
            );
          }

          await _pumpWidget(tester, list([msg(1, 'first edited'), m2]));
          expect(find.text('first edited'), findsOneWidget);
          expect(tester.element(firstFinder), same(firstElement));
        } finally {
          await tester.pumpWidget(const SizedBox());
          h.dispose();
        }
      },
    );
  });
}
