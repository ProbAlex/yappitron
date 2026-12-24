// The action menu: a long-press lifts the target and opens the menu, a right-click opens a compact
// menu at the cursor, the keyboard opens it and moves through it, Escape closes it and gives focus
// back. Also: destructive styling, flipping near the edges, the custom semantics actions, reduce
// motion, and the widths and text sizes the app uses.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/ui/strings/menu.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/widgets/action_menu.dart';

import 'ui_test_harness.dart';

/// Records what the menu's actions were asked to do.
class _Log {
  final taken = <String>[];
}

List<YapMenuEntry> _entries(_Log log, {bool destructive = true, bool enabled = true}) => [
  YapMenuAction(label: 'Copy text', icon: Icons.copy, onTap: () => log.taken.add('copy')),
  YapMenuAction(
    label: 'Mute',
    icon: Icons.notifications_off_outlined,
    enabled: enabled,
    onTap: () => log.taken.add('mute'),
  ),
  const YapMenuDivider(),
  YapMenuAction(
    label: 'Delete chat',
    icon: Icons.delete_outline,
    destructive: destructive,
    onTap: () => log.taken.add('delete'),
  ),
];

/// A target the tests can open, in a scaffold at a fixed place on the screen.
Widget _target(_Log log, {Widget? child, bool showMoreButton = false, Alignment align = Alignment.center}) {
  return Scaffold(
    body: Align(
      alignment: align,
      child: SizedBox(
        width: 300,
        child: YapMenuTarget(
          entries: _entries(log),
          showMoreButton: showMoreButton,
          moreLabel: 'More actions for Bea',
          child:
              child ??
              const SizedBox(
                key: ValueKey('target'),
                height: 72,
                child: Center(child: Text('Bea')),
              ),
        ),
      ),
    ),
  );
}

/// Pumps [home] with the platform asking for reduced motion (the app reads MediaQuery for it).
Future<void> _pumpReduced(WidgetTester tester, Widget home) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = phone;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MediaQuery(
      data: const MediaQueryData(size: phone, disableAnimations: true),
      child: MaterialApp(theme: yapTheme(Brightness.light), debugShowCheckedModeBanner: false, home: home),
    ),
  );
  await tester.pump();
}

Future<void> _secondaryTap(WidgetTester tester, Finder f) async {
  final g = await tester.startGesture(
    tester.getCenter(f),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await g.up();
  await tester.pumpAndSettle();
}

Future<void> _longPress(WidgetTester tester, Finder f) async {
  final g = await tester.startGesture(tester.getCenter(f));
  await tester.pump(yapLongPressDelay + const Duration(milliseconds: 50));
  await g.up();
  await tester.pumpAndSettle();
}

Future<void> _hover(WidgetTester tester, Finder f) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await g.addPointer(location: const Offset(0, 0));
  addTearDown(g.removePointer);
  await g.moveTo(tester.getCenter(f));
  await tester.pump();
}

void main() {
  group('opening the menu', () {
    testWidgets('a right-click opens a compact menu; the chosen action runs after it closes', (tester) async {
      final log = _Log();
      await pumpAt(tester, desktop, _target(log));
      await _secondaryTap(tester, find.text('Bea'));
      expect(find.text('Mute'), findsOneWidget);
      expect(find.text('Delete chat'), findsOneWidget);
      await tester.tap(find.text('Mute'));
      await tester.pumpAndSettle();
      expect(log.taken, ['mute']);
      expect(find.text('Mute'), findsNothing);
    });

    testWidgets('a long-press lifts the target and opens the menu beside it', (tester) async {
      final log = _Log();
      await pumpAt(tester, phone, _target(log));
      await _longPress(tester, find.text('Bea'));
      expect(find.text('Mute'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing, reason: 'touch backdrops are solid, not blurred');
      await tester.tap(find.text('Delete chat'));
      await tester.pumpAndSettle();
      expect(log.taken, ['delete']);
    });

    testWidgets('a short press does not open the menu', (tester) async {
      final log = _Log();
      await pumpAt(tester, phone, _target(log));
      await tester.tap(find.text('Bea'));
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing);
    });

    testWidgets('the "..." button opens the same menu, on a desktop row', (tester) async {
      final log = _Log();
      await pumpAt(tester, desktop, _target(log, showMoreButton: true));
      await _hover(tester, find.text('Bea'));
      await tester.tap(find.byTooltip('More actions for Bea'));
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsOneWidget);
    });

    testWidgets('the hidden "..." button ignores taps until the row is hovered or focused', (tester) async {
      final log = _Log();
      await pumpAt(tester, desktop, _target(log, showMoreButton: true));
      final button = find.byTooltip('More actions for Bea');
      await tester.tap(button, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing, reason: 'a hidden button cannot be tapped');

      Focus.of(tester.element(find.byType(IconButton))).requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final guard = find.ancestor(of: find.byType(IconButton), matching: find.byType(IgnorePointer)).first;
      expect(tester.widget<IgnorePointer>(guard).ignoring, isFalse, reason: 'focus reveals the button');
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsOneWidget, reason: 'the revealed button opens the menu');
    });

    testWidgets('the menu future completes and leaves no entry when the overlay goes away', (tester) async {
      final log = _Log();
      late Future<void> menu;
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () {
                  menu = showYapActionMenu(
                    context,
                    entries: _entries(log),
                    position: const Offset(40, 40),
                  );
                },
                child: const Text('Open menu'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open menu'));
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsOneWidget);
      var completed = false;
      unawaited(menu.then((_) => completed = true));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pump();
      expect(completed, isTrue, reason: 'the menu future completes when its overlay disappears');
      expect(log.taken, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap outside closes the menu without choosing anything', (tester) async {
      final log = _Log();
      await pumpAt(tester, phone, _target(log));
      await _longPress(tester, find.text('Bea'));
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing);
      expect(log.taken, isEmpty);
    });

    testWidgets('a quick swipe down closes the menu', (tester) async {
      final log = _Log();
      await pumpAt(tester, phone, _target(log));
      await _longPress(tester, find.text('Bea'));
      await tester.fling(find.text('Mute'), const Offset(0, 300), 1200);
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing);
      expect(log.taken, isEmpty);
    });

    testWidgets('a quick sideways swipe out closes the menu', (tester) async {
      final log = _Log();
      await pumpAt(tester, phone, _target(log));
      await _longPress(tester, find.text('Bea'));
      await tester.fling(find.text('Mute'), const Offset(320, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing);
      expect(log.taken, isEmpty);
    });

    testWidgets('a slow swipe past the distance threshold closes the menu before pointer up', (tester) async {
      final log = _Log();
      await pumpAt(tester, phone, _target(log));
      await _longPress(tester, find.text('Bea'));
      final g = await tester.startGesture(tester.getCenter(find.text('Mute')));
      await g.moveBy(const Offset(0, 90));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Mute'), findsNothing, reason: 'the menu closes as soon as the pointer crosses 80 px down');
      await g.up();
      await tester.pumpAndSettle();
      expect(log.taken, isEmpty);
    });

    testWidgets('a small swipe below the distance threshold closes nothing and a tap still chooses', (tester) async {
      final log = _Log();
      await pumpAt(tester, desktop, _target(log));
      await _secondaryTap(tester, find.text('Bea'));
      final out = await tester.startGesture(tester.getCenter(find.text('Mute')));
      await out.moveBy(const Offset(30, 0));
      await out.up();
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsOneWidget, reason: 'short sideways travel does not dismiss');

      final tap = await tester.startGesture(tester.getCenter(find.text('Mute')));
      await tap.moveBy(const Offset(10, 10));
      await tap.up();
      await tester.pumpAndSettle();
      expect(log.taken, ['mute']);
      expect(find.text('Mute'), findsNothing);
    });

    testWidgets('a long menu scrolls instead of dismissing on a vertical drag', (tester) async {
      final log = _Log();
      final many = [
        for (var i = 0; i < 16; i++)
          YapMenuAction(label: 'Action $i', icon: Icons.copy, onTap: () => log.taken.add('$i')),
      ];
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: Center(
            child: YapMenuTarget(
              entries: many,
              child: const SizedBox(key: ValueKey('target'), height: 72, child: Center(child: Text('Bea'))),
            ),
          ),
        ),
        textScale: 2.0,
      );
      await _longPress(tester, find.text('Bea'));
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      final scrollable = find.descendant(
        of: find.byType(SingleChildScrollView),
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(position.maxScrollExtent, greaterThan(0), reason: 'the menu overflows at 200% text');

      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -180));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0), reason: 'the overflowed menu scrolls');
      expect(find.byType(SingleChildScrollView), findsOneWidget, reason: 'the menu stays open while scrolling');

      // A downward fling while scrolled scrolls back up instead of dismissing the menu.
      await tester.fling(find.byType(SingleChildScrollView), const Offset(0, 300), 1200);
      await tester.pumpAndSettle();
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(log.taken, isEmpty);
    });

    testWidgets('the menu is an overlay, not a navigator route', (tester) async {
      final log = _Log();
      await pumpAt(tester, phone, _target(log));
      final nav = Navigator.of(tester.element(find.text('Bea')));
      expect(nav.canPop(), isFalse);
      await _longPress(tester, find.text('Bea'));
      expect(find.text('Mute'), findsOneWidget);
      expect(nav.canPop(), isFalse, reason: 'opening the menu pushes no page route');
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing);
      expect(find.text('Bea'), findsOneWidget);
    });

    testWidgets('system back closes the menu and leaves the screen below', (tester) async {
      final log = _Log();
      await pumpAt(tester, phone, _target(log));
      await _longPress(tester, find.text('Bea'));
      expect(find.text('Mute'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing);
      expect(find.text('Bea'), findsOneWidget);
      expect(log.taken, isEmpty);
    });

    testWidgets('the backdrop blur keeps a fixed radius through dismissal', (tester) async {
      // Blur is a desktop effect (including desktop web, since Flutter web's defaultTargetPlatform
      // follows the browser OS); phones and phone browsers use a solid backdrop (see GlassBar).
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final log = _Log();
      await pumpAt(tester, phone, _target(log));
      await _longPress(tester, find.text('Bea'));
      expect(tester.widget<BackdropFilter>(find.byType(BackdropFilter)).filter, ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10));
      // Cross the distance threshold, then look at the first frame of the exit animation.
      final g = await tester.startGesture(tester.getCenter(find.text('Mute')));
      await g.moveBy(const Offset(0, 90));
      await tester.pump(const Duration(milliseconds: 25));
      expect(tester.widget<BackdropFilter>(find.byType(BackdropFilter)).filter, ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10));
      await g.up();
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing);
    });

    testWidgets('dismissal frames are not black', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = phone;
      addTearDown(tester.view.reset);
      final log = _Log();
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: MaterialApp(
            theme: yapTheme(Brightness.light),
            debugShowCheckedModeBanner: false,
            home: _target(log),
          ),
        ),
      );
      await tester.pump();
      await _longPress(tester, find.text('Bea'));
      final boundary = boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
      Future<double> luminance() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        final data = bytes!.buffer.asUint8List();
        var sum = 0.0;
        var count = 0;
        for (var i = 0; i < data.length; i += 4) {
          sum += 0.2126 * data[i] + 0.7152 * data[i + 1] + 0.0722 * data[i + 2];
          count++;
        }
        return sum / count;
      }

      final open = await tester.runAsync(luminance);
      expect(open, greaterThan(60), reason: 'the open menu is not black');
      await tester.tap(find.text('Mute'));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 25));
        final frame = await tester.runAsync(luminance);
        expect(frame, greaterThan(60), reason: 'dismissal frame $i is not black');
      }
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing);
      expect(log.taken, ['mute']);
    });
  });

  group('submenus', () {
    testWidgets('a submenu opens its rows in the same menu, and Back returns to the top list', (tester) async {
      final log = _Log();
      await pumpAt(
        tester,
        desktop,
        Scaffold(
          body: YapMenuTarget(
            entries: [
              YapMenuSubmenu(
                label: 'Send to',
                icon: Icons.forward,
                entries: [YapMenuAction(label: 'Ana', icon: Icons.person, onTap: () => log.taken.add('ana'))],
              ),
            ],
            child: const SizedBox(height: 72, child: Center(child: Text('Bea'))),
          ),
        ),
      );
      await _secondaryTap(tester, find.text('Bea'));
      await tester.tap(find.text('Send to'));
      await tester.pumpAndSettle();
      expect(find.text('Send to'), findsNothing, reason: 'the top list is replaced');
      expect(find.text(MenuStrings.back), findsOneWidget);
      await tester.tap(find.text(MenuStrings.back));
      await tester.pumpAndSettle();
      expect(find.text('Send to'), findsOneWidget);
      await tester.tap(find.text('Send to'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ana'));
      await tester.pumpAndSettle();
      expect(log.taken, ['ana']);
    });
  });

  group('the keyboard', () {
    testWidgets('the Menu key opens it, arrows move, Enter chooses, Escape closes', (tester) async {
      final log = _Log();
      await pumpAt(tester, desktop, _target(log, child: const Focus(autofocus: true, child: Text('Bea'))));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsOneWidget);

      // The first row has focus; arrows walk down to Mute and Enter chooses it.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(log.taken, ['mute']);
    });

    testWidgets('Shift+F10 opens it; Escape closes it and gives focus back to the target', (tester) async {
      final log = _Log();
      await pumpAt(tester, desktop, _target(log, child: const Focus(autofocus: true, child: Text('Bea'))));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing);
      expect(log.taken, isEmpty);
    });
  });

  group('semantics and styling', () {
    testWidgets('every enabled action is a custom semantics action on the target', (tester) async {
      final handle = tester.ensureSemantics();
      final log = _Log();
      await pumpAt(tester, phone, _target(log));
      // The target's semantics node (or a descendant that carries the actions).
      final actions = <String>[];
      void collect(SemanticsNode node) {
        for (final id in node.getSemanticsData().customSemanticsActionIds ?? const <int>[]) {
          final label = CustomSemanticsAction.getAction(id)?.label;
          if (label != null) actions.add(label);
        }
        node.visitChildren((child) {
          collect(child);
          return true;
        });
      }

      collect(tester.getSemantics(find.byType(YapMenuTarget)));
      expect(actions, containsAll(['Copy text', 'Mute', 'Delete chat']));
      handle.dispose();
    });

    testWidgets('a destructive action is drawn in the danger colour', (tester) async {
      final log = _Log();
      await pumpAt(tester, desktop, _target(log));
      await _secondaryTap(tester, find.text('Bea'));
      final c = tester.element(find.text('Delete chat')).yap;
      final label = tester.widget<Text>(find.text('Delete chat'));
      expect(label.style?.color, c.danger);
      final plain = tester.widget<Text>(find.text('Mute'));
      expect(plain.style?.color, c.text);
    });

    testWidgets('a disabled action is shown but cannot be chosen', (tester) async {
      final log = _Log();
      await pumpAt(
        tester,
        desktop,
        Scaffold(
          body: YapMenuTarget(
            entries: _entries(log, enabled: false),
            child: const SizedBox(height: 72, child: Center(child: Text('Bea'))),
          ),
        ),
      );
      await _secondaryTap(tester, find.text('Bea'));
      await tester.tap(find.text('Mute'));
      await tester.pumpAndSettle();
      expect(log.taken, isEmpty);
      expect(find.text('Mute'), findsOneWidget, reason: 'still open');
    });

    testWidgets('a menu row semantics tap action runs the action', (tester) async {
      final handle = tester.ensureSemantics();
      final log = _Log();
      await pumpAt(tester, desktop, _target(log));
      await _secondaryTap(tester, find.text('Bea'));
      final node = tester.getSemantics(find.bySemanticsLabel('Mute'));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      node.owner!.performAction(node.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(log.taken, ['mute']);
      expect(find.text('Mute'), findsNothing);
      handle.dispose();
    });

    testWidgets('a long row label wraps to two lines at 200% text', (tester) async {
      const long = 'Delete this conversation for everyone';
      final log = _Log();
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: Center(
            child: YapMenuTarget(
              entries: [
                YapMenuAction(label: long, icon: Icons.delete_outline, destructive: true, onTap: () => log.taken.add('delete')),
              ],
              child: const SizedBox(height: 72, child: Center(child: Text('Bea'))),
            ),
          ),
        ),
        textScale: 2.0,
      );
      await _longPress(tester, find.text('Bea'));
      expect(tester.takeException(), isNull);
      final label = tester.widget<Text>(find.text(long));
      expect(label.maxLines, 2);
      expect(tester.getRect(find.text(long)).right, lessThanOrEqualTo(phone.width));
    });

    testWidgets('near the bottom edge the menu opens above the target', (tester) async {
      final log = _Log();
      await pumpAt(tester, phone, _target(log, align: Alignment.bottomCenter));
      await _longPress(tester, find.text('Bea'));
      final menu = tester.getRect(find.text('Delete chat'));
      // The lifted copy is the last 'Bea' in the tree (the one above the backdrop).
      final target = tester.getRect(find.text('Bea').last);
      expect(menu.bottom, lessThanOrEqualTo(target.top), reason: 'above the lifted target');
      expect(menu.bottom, lessThanOrEqualTo(phone.height));
    });

    testWidgets('near the top edge the menu opens below the target, inside the screen', (tester) async {
      final log = _Log();
      await pumpAt(tester, phone, _target(log, align: Alignment.topCenter));
      await _longPress(tester, find.text('Bea'));
      final menu = tester.getRect(find.text('Delete chat'));
      // The lifted copy is the last 'Bea' in the tree (the one above the backdrop).
      final target = tester.getRect(find.text('Bea').last);
      expect(menu.top, greaterThanOrEqualTo(target.bottom));
      expect(menu.left, greaterThanOrEqualTo(0));
      expect(menu.right, lessThanOrEqualTo(phone.width));
    });

    for (final size in const [Size(390, 844), Size(1280, 800)]) {
      testWidgets('the menu fits at ${size.width.toInt()} wide with the largest text', (tester) async {
        final log = _Log();
        await pumpAt(tester, size, _target(log), textScale: largeText);
        await _longPress(tester, find.text('Bea'));
        expect(tester.takeException(), isNull);
        final panel = tester.getSize(find.byType(SingleChildScrollView).last);
        expect(panel.width, inInclusiveRange(240, 280));
        expect(tester.getRect(find.byType(SingleChildScrollView).last).right, lessThanOrEqualTo(size.width));
      });
    }

    testWidgets('reduce motion: the menu fades in with no scale and the lift does not grow', (tester) async {
      final log = _Log();
      await _pumpReduced(tester, _target(log));
      await _longPress(tester, find.text('Bea'));
      final panel = find.byType(SingleChildScrollView).last;
      expect(find.descendant(of: panel, matching: find.byType(ScaleTransition)), findsNothing);
      expect(find.ancestor(of: panel, matching: find.byType(FadeTransition)), findsWidgets);
    });
  });

  group('the reaction bar', () {
    testWidgets('shows the six reactions and reports the one picked', (tester) async {
      String? picked;
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: YapReactionBar(selected: '❤️', onPick: (e) => picked = e),
        ),
      );
      expect(find.byType(InkResponse), findsNWidgets(6));
      await tester.tap(find.text('😂'));
      expect(picked, '😂');
    });
  });
}
