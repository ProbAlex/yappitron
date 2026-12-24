// Swipe row actions and their gesture arena: swipes reveal pin/read and mute/delete, the callbacks
// fire, a press-pause-swipe still beats the long-press menu, tapping an open row closes it,
// desktop platforms (even narrow windows) never enable swipes, and row action errors show a
// SnackBar instead of disappearing.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/ui/home/chat_actions_ui.dart';
import 'package:yappitron/src/ui/home/chat_row.dart';
import 'package:yappitron/src/ui/home/swipe_row.dart';
import 'package:yappitron/src/ui/strings/chat_actions.dart';
import 'package:yappitron/src/ui/strings/menu.dart';
import 'package:yappitron/src/ui/theme/widgets.dart';
import 'package:yappitron/src/ui/widgets/action_menu.dart';

import 'ui_test_harness.dart';

class _Calls {
  final pin = <String>[];
  final read = <String>[];
  final mute = <String>[];
  final delete = <String>[];
}

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Widget _rowHarness(
  _Calls calls, {
  int unread = 3,
  VoidCallback? onTap,
  String title = 'Bea',
  bool includeMenu = true,
}) {
  final pin = YapMenuAction(
    label: ChatActionStrings.pin,
    icon: Icons.push_pin_outlined,
    onTap: () => calls.pin.add(title),
  );
  final read = YapMenuAction(
    label: unread > 0 ? ChatActionStrings.markRead : ChatActionStrings.markUnread,
    icon: Icons.mark_chat_read_outlined,
    onTap: () => calls.read.add(title),
  );
  final mute = YapMenuAction(
    label: ChatActionStrings.muteTitle,
    icon: Icons.notifications_off_outlined,
    onTap: () => calls.mute.add(title),
  );
  final delete = YapMenuAction(
    label: ChatActionStrings.deleteConfirmAction,
    icon: Icons.delete_outline,
    destructive: true,
    onTap: () => calls.delete.add(title),
  );
  return Scaffold(
    body: ListView(
      children: [
        ChatRow(
          leading: YapAvatar(name: title),
          title: title,
          preview: 'See you at six',
          time: '09:30',
          unread: unread,
          onTap: onTap,
          swipeStart: [pin, read],
          swipeEnd: [mute, delete],
          menu: includeMenu
              ? [
                  read,
                  pin,
                  const YapMenuDivider(),
                  mute,
                  const YapMenuDivider(),
                  YapMenuAction(
                    label: ChatActionStrings.deleteChat,
                    icon: Icons.delete_outline,
                    destructive: true,
                    onTap: () => calls.delete.add('$title menu'),
                  ),
                ]
              : const [],
        ),
      ],
    ),
  );
}

/// The action label inside the moved row for [title] (both panels stay in the tree).
Finder rowAction(String title, String label) => find.descendant(
  of: find.byWidgetPredicate((w) => w is ChatRow && w.title == title),
  matching: find.text(label),
);

void main() {
  group('swipe row', () {
    testWidgets('swipe left reveals mute and delete; tapping Delete calls back', (tester) async {
      final calls = _Calls();
      await pumpAt(tester, phone, _rowHarness(calls));
      await tester.drag(find.text('Bea').first, const Offset(-260, 0));
      await settle(tester);
      await tester.tap(rowAction('Bea', ChatActionStrings.deleteConfirmAction));
      await settle(tester);
      expect(calls.delete, ['Bea']);
      expect(calls.mute, isEmpty);
    });

    testWidgets('swipe left and tap Mute, swipe right and tap Pin / Mark as read', (tester) async {
      final calls = _Calls();
      await pumpAt(tester, phone, _rowHarness(calls));

      await tester.drag(find.text('Bea').first, const Offset(-260, 0));
      await settle(tester);
      await tester.tap(rowAction('Bea', ChatActionStrings.muteTitle));
      await settle(tester);
      expect(calls.mute, ['Bea']);

      await tester.drag(find.text('Bea').first, const Offset(260, 0));
      await settle(tester);
      await tester.tap(rowAction('Bea', ChatActionStrings.pin));
      await settle(tester);
      expect(calls.pin, ['Bea']);

      await tester.drag(find.text('Bea').first, const Offset(260, 0));
      await settle(tester);
      await tester.tap(rowAction('Bea', ChatActionStrings.markRead));
      await settle(tester);
      expect(calls.read, ['Bea']);
    });

    testWidgets('a press-pause-swipe still wins the arena over the long-press menu', (tester) async {
      final calls = _Calls();
      await pumpAt(tester, phone, _rowHarness(calls));
      final gesture = await tester.startGesture(tester.getCenter(find.text('Bea').first));
      await tester.pump(const Duration(milliseconds: 180));
      await gesture.moveBy(const Offset(-24, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(-220, 0));
      await tester.pump();
      await gesture.up();
      await settle(tester);

      expect(find.text(ChatActionStrings.deleteChat), findsNothing, reason: 'the long-press menu did not open');
      await tester.tap(rowAction('Bea', ChatActionStrings.deleteConfirmAction));
      await settle(tester);
      expect(calls.delete, ['Bea']);
    });

    testWidgets('a swipe panel action exposes a semantics tap and fills the row height', (tester) async {
      final semantics = tester.ensureSemantics();
      final calls = _Calls();
      await pumpAt(tester, phone, _rowHarness(calls));
      await tester.drag(find.text('Bea').first, const Offset(-260, 0));
      await settle(tester);

      final node = tester.getSemantics(find.bySemanticsLabel(ChatActionStrings.deleteConfirmAction).first);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      // The panel tile, not just the text, takes taps over the full row height.
      final row = tester.getRect(find.byType(ChatRow));
      await tester.tapAt(Offset(row.right - 40, row.top + 6));
      await settle(tester);
      expect(calls.delete, ['Bea']);

      await tester.drag(find.text('Bea').first, const Offset(-260, 0));
      await settle(tester);
      final again = tester.getSemantics(find.bySemanticsLabel(ChatActionStrings.deleteConfirmAction).first);
      again.owner!.performAction(again.id, SemanticsAction.tap);
      await settle(tester);
      expect(calls.delete, ['Bea', 'Bea']);
      semantics.dispose();
    });

    testWidgets('starting a horizontal swipe clears the pressed row scale', (tester) async {
      final calls = _Calls();
      await pumpAt(tester, phone, _rowHarness(calls));
      final gesture = await tester.startGesture(tester.getCenter(find.text('Bea').first));
      await tester.pump();
      expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, lessThan(1));
      await gesture.moveBy(const Offset(-120, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, 1);
      await gesture.up();
      await settle(tester);
    });

    testWidgets('tapping an open row closes the panel instead of opening the chat', (tester) async {
      final calls = _Calls();
      var taps = 0;
      await pumpAt(tester, phone, _rowHarness(calls, onTap: () => taps++));
      await tester.drag(find.text('Bea').first, const Offset(-260, 0));
      await settle(tester);
      await tester.tap(find.byType(ListTile), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(taps, 0);
      expect(calls.delete, isEmpty);

      await tester.tap(find.byType(ListTile));
      await tester.pumpAndSettle();
      expect(taps, 1);
    });

    testWidgets('desktop mouse drag does not activate swipe panels or open the chat', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = _Calls();
      var taps = 0;
      await pumpAt(tester, const Size(780, 700), _rowHarness(calls, onTap: () => taps++));
      final g = await tester.startGesture(tester.getCenter(find.text('Bea').first), kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
      await g.moveBy(const Offset(-160, 0));
      await tester.pump();
      await g.up();
      await settle(tester);
      expect(taps, 0);
      expect(calls.delete, isEmpty);
    });

    testWidgets('desktop platforms keep SwipeRow disabled even in a narrow window', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = _Calls();
      await pumpAt(tester, const Size(780, 700), _rowHarness(calls));
      expect(find.byType(SwipeRow), findsOneWidget);
      expect(tester.widget<SwipeRow>(find.byType(SwipeRow)).enabled, isFalse);
      await tester.drag(find.text('Bea').first, const Offset(-260, 0));
      await settle(tester);
      expect(find.text(ChatActionStrings.deleteConfirmAction), findsNothing);
      expect(calls.delete, isEmpty);
    });

    testWidgets('a phone platform enables SwipeRow when the window is narrow', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = _Calls();
      await pumpAt(tester, phone, _rowHarness(calls));
      expect(tester.widget<SwipeRow>(find.byType(SwipeRow)).enabled, isTrue);
    });

    testWidgets('the long-press menu still opens from the row and closes cleanly', (tester) async {
      final calls = _Calls();
      await pumpAt(tester, phone, _rowHarness(calls));
      final g = await tester.startGesture(tester.getCenter(find.text('Bea').first));
      await tester.pump(yapLongPressDelay + const Duration(milliseconds: 50));
      await g.up();
      await tester.pumpAndSettle();
      expect(find.text(ChatActionStrings.deleteChat), findsOneWidget);
      await tester.tap(find.text(ChatActionStrings.deleteChat));
      await tester.pumpAndSettle();
      expect(calls.delete, ['Bea menu']);
      expect(find.text(ChatActionStrings.deleteChat), findsNothing);
    });
  });

  group('row action errors', () {
    Widget errorButton(Future<bool> Function(BuildContext) run, ValueChanged<bool?> onResult, String label) => Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => unawaited(run(context).then(onResult)),
            child: Text(label),
          ),
        ),
      ),
    );

    testWidgets('a refused action shows its message', (tester) async {
      bool? result;
      await pumpAt(
        tester,
        phone,
        errorButton((context) => runChatAction(context, () async {
          throw ApiException(500, 'Server said no');
        }), (v) => result = v, 'refuse'),
      );
      await tester.tap(find.text('refuse'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(result, isFalse);
      expect(find.text('Server said no'), findsOneWidget);
    });

    testWidgets('a generic failure shows the fallback message', (tester) async {
      bool? result;
      await pumpAt(
        tester,
        phone,
        errorButton((context) => runChatAction(context, () async {
          throw StateError('boom');
        }), (v) => result = v, 'fail'),
      );
      await tester.tap(find.text('fail'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(result, isFalse);
      expect(find.text(MenuStrings.actionFailed), findsOneWidget);
    });
  });
}
