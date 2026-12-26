// Widget tests for the shared design widgets. Animations here are driven with pump(duration)
// rather than pumpAndSettle, because several of them loop while live. Runs with:
//   flutter test test/theme_widgets_test.dart
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/ui/theme/bubble_cluster.dart';
import 'package:yappitron/src/ui/theme/ghost_bubble.dart';
import 'package:yappitron/src/ui/theme/glass_bar.dart';
import 'package:yappitron/src/ui/theme/glow_send_button.dart';
import 'package:yappitron/src/ui/theme/haptics.dart';
import 'package:yappitron/src/ui/theme/live_glow.dart';
import 'package:yappitron/src/ui/theme/skeleton.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/theme/widgets.dart';
import 'package:yappitron/src/ui/theme/yap_sheet.dart';

/// Pumps [child] in the app theme. [reduceMotion] sets the platform's disableAnimations flag.
Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Brightness brightness = Brightness.light,
  bool reduceMotion = false,
  bool highContrast = false,
  Size size = const Size(390, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(
        size: size,
        disableAnimations: reduceMotion,
        highContrast: highContrast,
      ),
      child: MaterialApp(
        theme: yapThemeFor(brightness, 'tidepool'),
        home: Scaffold(body: Center(child: child)),
      ),
    ),
  );
}

/// Records every HapticFeedback call made through the platform channel.
List<String> _recordHaptics(WidgetTester tester) {
  final calls = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'HapticFeedback.vibrate') {
        calls.add(call.arguments as String);
      }
      return null;
    },
  );
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  });
  return calls;
}

void main() {
  group('GlassBar', () {
    testWidgets('blurs over content on desktop by default', (tester) async {
      // The test platform defaults to Android (touch-first), where bars stay solid.
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      GlassBar.blurEnabled = true;
      addTearDown(() => GlassBar.blurEnabled = true);
      await _pump(tester, const GlassBar(child: Text('Chats')));
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(find.text('Chats'), findsOneWidget);
    });

    testWidgets('uses a solid surface when blur is disabled', (tester) async {
      GlassBar.blurEnabled = false;
      addTearDown(() => GlassBar.blurEnabled = true);
      await _pump(tester, const GlassBar(child: Text('Chats')));
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('Chats'), findsOneWidget);
    });

    testWidgets(
      'uses a solid surface when the platform asks for high contrast',
      (tester) async {
        await _pump(
          tester,
          const GlassBar(child: Text('Chats')),
          highContrast: true,
        );
        expect(find.byType(BackdropFilter), findsNothing);
      },
    );
  });

  group('YapAvatar', () {
    testWidgets('shows a gradient monogram with a semantics label', (
      tester,
    ) async {
      await _pump(tester, const YapAvatar(name: 'alex'));
      expect(find.text('A'), findsOneWidget);
      expect(find.bySemanticsLabel('alex'), findsOneWidget);
      final decorated = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(YapAvatar),
              matching: find.byType(Container),
            )
            .first,
      );
      final deco = decorated.decoration as BoxDecoration;
      expect(deco.gradient, isA<LinearGradient>());
    });

    testWidgets('live rings the avatar with a glow only while live', (
      tester,
    ) async {
      await _pump(tester, const YapAvatar(name: 'bo', live: true));
      expect(find.byType(LiveGlow), findsOneWidget);
      await _pump(tester, const YapAvatar(name: 'bo'));
      expect(find.byType(LiveGlow), findsNothing);
    });

    test('initials and gradient ends are stable', () {
      expect(YapAvatar.initialFor('  zoe'), 'Z');
      expect(YapAvatar.initialFor(''), '?');
      final (a, b) = YapAvatar.gradientFor(YapColors.light, 'alex');
      expect(a, YapColors.light.members[1]);
      expect(a, isNot(b));
    });
  });

  group('LiveGlow', () {
    testWidgets('draws no glow when inactive', (tester) async {
      await _pump(
        tester,
        const LiveGlow(active: false, child: SizedBox(width: 40, height: 40)),
      );
      expect(_shadowCount(tester), 0);
      expect(
        find.descendant(
          of: find.byType(LiveGlow),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
    });

    testWidgets('breathes while active, then stops when it turns off', (
      tester,
    ) async {
      Widget glow(bool on) =>
          LiveGlow(active: on, child: const SizedBox(width: 40, height: 40));
      await _pump(tester, glow(true));
      final firstOpacity = _glowFadeOpacity(tester);
      final firstShadow = _glowShadow(tester);
      await tester.pump(const Duration(milliseconds: 800));
      final laterOpacity = _glowFadeOpacity(tester);
      final laterShadow = _glowShadow(tester);
      expect(laterOpacity, isNot(firstOpacity));
      expect(laterShadow.blurRadius, firstShadow.blurRadius);
      expect(laterShadow.color, firstShadow.color);
      expect(_shadowCount(tester), 1);

      await _pump(tester, glow(false));
      await tester.pump(const Duration(milliseconds: 100));
      expect(_shadowCount(tester), 0);
      expect(
        find.descendant(
          of: find.byType(LiveGlow),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('holds still at mid strength with reduced motion', (
      tester,
    ) async {
      await _pump(
        tester,
        const LiveGlow(active: true, child: SizedBox(width: 40, height: 40)),
        reduceMotion: true,
      );
      final firstOpacity = _glowFadeOpacity(tester);
      final firstShadow = _glowShadow(tester);
      await tester.pump(const Duration(milliseconds: 800));
      expect(_glowFadeOpacity(tester), firstOpacity);
      final laterShadow = _glowShadow(tester);
      expect(laterShadow.blurRadius, firstShadow.blurRadius);
      expect(laterShadow.color, firstShadow.color);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });

  group('GhostBubble', () {
    testWidgets('shows the typed text and a caret', (tester) async {
      await _pump(tester, const GhostBubble(text: 'hello there'));
      expect(find.byType(GhostBubble), findsOneWidget);
      expect(find.bySemanticsLabel('hello there'), findsOneWidget);
      final rich = tester.widget<RichText>(find.byType(RichText).first);
      expect(rich.text.toPlainText(), contains('hello there'));
    });

    testWidgets('new letters ease in one by one', (tester) async {
      await _pump(tester, const GhostBubble(text: 'hi'));
      await _pump(tester, const GhostBubble(text: 'hi!'));
      // Early in the ease, the new letter is not yet fully opaque.
      await tester.pump(const Duration(milliseconds: 40));
      expect(_lastLetterAlpha(_ghostText(tester)), lessThan(1));
      await tester.pump(const Duration(milliseconds: 400));
      expect(_lastLetterAlpha(_ghostText(tester)), 1);
    });

    testWidgets('reduced motion shows the new letter at once', (tester) async {
      await _pump(tester, const GhostBubble(text: 'hi'), reduceMotion: true);
      await _pump(tester, const GhostBubble(text: 'hi!'), reduceMotion: true);
      await tester.pump();
      expect(_lastLetterAlpha(_ghostText(tester)), 1);
    });

    testWidgets('the three-dot variant renders and is labelled', (
      tester,
    ) async {
      await _pump(tester, const GhostDots());
      expect(find.bySemanticsLabel('Typing'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
    });

    test('bubble corners: sender side tight inside a run, tail at the end', () {
      final single = BubbleCluster.radii(
        mine: false,
        position: BubblePosition.single,
      );
      final middle = BubbleCluster.radii(
        mine: false,
        position: BubblePosition.middle,
      );
      final first = BubbleCluster.radii(
        mine: true,
        position: BubblePosition.first,
      );
      expect(single.topLeft.x, BubbleCluster.round);
      expect(single.bottomLeft.x, BubbleCluster.tight);
      expect(middle.topLeft.x, BubbleCluster.tight);
      expect(middle.bottomLeft.x, BubbleCluster.tight);
      expect(first.topRight.x, BubbleCluster.round);
      expect(first.bottomRight.x, BubbleCluster.tight);
      expect(first.topLeft.x, BubbleCluster.round);
      expect(BubblePosition.last.hasTail, isTrue);
      expect(BubblePosition.middle.hasTail, isFalse);
      expect(
        BubbleCluster.positionFor(sameAsPrevious: true, sameAsNext: false),
        BubblePosition.last,
      );
      expect(
        BubbleCluster.gapBefore(BubblePosition.middle),
        lessThan(BubbleCluster.gapBefore(BubblePosition.single)),
      );
    });
  });

  group('YapSheet', () {
    testWidgets('a phone shows a bottom sheet with a drag handle', (
      tester,
    ) async {
      await _pump(
        tester,
        Builder(
          builder: (context) => FilledButton(
            onPressed: () => YapSheet.show<void>(
              context,
              builder: (_) => const Text('Sheet body'),
            ),
            child: const Text('Open'),
          ),
        ),
        size: const Size(390, 800),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Sheet body'), findsOneWidget);
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('a wide screen shows a centred panel', (tester) async {
      await _pump(
        tester,
        Builder(
          builder: (context) => FilledButton(
            onPressed: () => YapSheet.show<void>(
              context,
              builder: (_) => const Text('Panel body'),
            ),
            child: const Text('Open'),
          ),
        ),
        size: const Size(1024, 800),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Panel body'), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(YapSheet.isWide(tester.element(find.text('Panel body'))), isTrue);
    });
  });

  group('YapSkeleton', () {
    testWidgets('shimmers while motion is allowed', (tester) async {
      await _pump(tester, const YapSkeletonRow());
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.binding.hasScheduledFrame, isTrue);
    });

    testWidgets('is still with reduced motion', (tester) async {
      await _pump(tester, const YapSkeletonRow(), reduceMotion: true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(find.byType(YapSkeleton), findsNWidgets(3));
    });
  });

  group('GlowSendButton', () {
    testWidgets('calls back on tap and records a haptic when enabled', (
      tester,
    ) async {
      Haptics.enabled = true;
      addTearDown(() => Haptics.enabled = true);
      final calls = _recordHaptics(tester);
      var sent = 0;
      await _pump(
        tester,
        GlowSendButton(
          icon: Icons.send,
          active: true,
          tooltip: 'Send',
          semanticLabel: 'Send message',
          onPressed: () => sent++,
        ),
      );
      expect(find.bySemanticsLabel('Send message'), findsOneWidget);
      await tester.tap(find.byType(GlowSendButton));
      await tester.pump(const Duration(milliseconds: 400));
      expect(sent, 1);
      expect(calls, ['HapticFeedbackType.mediumImpact']);
    });

    testWidgets('is disabled without a handler, and makes no haptic', (
      tester,
    ) async {
      final calls = _recordHaptics(tester);
      await _pump(
        tester,
        const GlowSendButton(icon: Icons.send, onPressed: null),
      );
      await tester.tap(find.byType(GlowSendButton), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 400));
      expect(calls, isEmpty);
    });
  });

  group('Haptics', () {
    testWidgets('honours the setting: nothing is sent when disabled', (
      tester,
    ) async {
      final calls = _recordHaptics(tester);
      Haptics.enabled = false;
      addTearDown(() => Haptics.enabled = true);
      Haptics.tick();
      Haptics.select();
      Haptics.impact();
      await tester.pump();
      expect(calls, isEmpty);
    });

    testWidgets('sends a platform haptic when enabled (native)', (
      tester,
    ) async {
      Haptics.enabled = true;
      final calls = _recordHaptics(tester);
      Haptics.select();
      await tester.pump();
      expect(calls, ['HapticFeedbackType.selectionClick']);
    });
  });

  group('YapEmptyState', () {
    for (final scene in YapScene.values) {
      testWidgets('draws the ${scene.name} scene with a title and an action', (
        tester,
      ) async {
        await _pump(
          tester,
          YapEmptyState(
            scene: scene,
            title: 'Nothing here yet',
            message: 'Start a chat to see it here.',
            action: FilledButton(onPressed: () {}, child: const Text('Start')),
          ),
        );
        expect(find.text('Nothing here yet'), findsOneWidget);
        expect(find.byType(CustomPaint), findsWidgets);
        expect(find.text('Start'), findsOneWidget);
      });
    }

    testWidgets('an icon still works for existing screens', (tester) async {
      await _pump(
        tester,
        const YapEmptyState(
          icon: Icons.lock,
          title: 'Locked',
          message: 'Unlock to see this.',
        ),
      );
      expect(find.byIcon(Icons.lock), findsOneWidget);
    });
  });
}

int _shadowCount(WidgetTester tester) {
  var n = 0;
  for (final box in tester.widgetList<DecoratedBox>(
    find.byType(DecoratedBox),
  )) {
    final d = box.decoration;
    if (d is BoxDecoration && d.boxShadow != null && d.boxShadow!.isNotEmpty) {
      n++;
    }
  }
  return n;
}

double _glowFadeOpacity(WidgetTester tester) {
  final fade = tester.widget<FadeTransition>(
    find.descendant(
      of: find.byType(LiveGlow),
      matching: find.byType(FadeTransition),
    ),
  );
  return fade.opacity.value;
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

TextSpan _ghostText(WidgetTester tester) =>
    tester
            .widget<RichText>(
              find.descendant(
                of: find.byType(GhostBubble),
                matching: find.byType(RichText),
              ),
            )
            .text
        as TextSpan;

/// Alpha of the newest letter: the one-character span that follows the settled text.
double _lastLetterAlpha(TextSpan root) {
  var alpha = -1.0;
  void walk(InlineSpan span) {
    if (span is! TextSpan) {
      return;
    }
    final text = span.text;
    if (text != null && text.length == 1) alpha = span.style?.color?.a ?? 1;
    for (final child in span.children ?? const <InlineSpan>[]) {
      walk(child);
    }
  }

  walk(root);
  return alpha;
}
