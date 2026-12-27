// The chat list: the pure preview and time helpers, the row states, swipe and menu actions (fake
// callbacks), and the list itself with a real YapApp (filters, search, states, the compose menu, the
// delete with undo, pin and mute). Run with: flutter test test/ui_home_test.dart
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/groups/group_tiles.dart';
import 'package:yappitron/src/ui/home/chat_list.dart';
import 'package:yappitron/src/ui/home/chat_preview.dart';
import 'package:yappitron/src/ui/home/chat_row.dart';
import 'package:yappitron/src/ui/home/swipe_row.dart';
import 'package:yappitron/src/ui/home_screen.dart';
import 'package:yappitron/src/ui/strings/chat.dart';
import 'package:yappitron/src/ui/strings/chat_actions.dart';
import 'package:yappitron/src/ui/strings/home.dart';
import 'package:yappitron/src/ui/strings/new_message.dart';
import 'package:yappitron/src/ui/theme/ghost_bubble.dart';
import 'package:yappitron/src/ui/theme/skeleton.dart';
import 'package:yappitron/src/ui/theme/widgets.dart';
import 'package:yappitron/src/ui/widgets/action_menu.dart';

import 'ui_test_harness.dart';

final _now = DateTime(2026, 12, 17, 15, 4);
final _key = Uint8List.fromList(List.filled(32, 7));

Conversation _chat(
  String id, {
  String? text,
  bool mine = false,
  String? sender,
  ConversationState state = ConversationState.joined,
  bool group = false,
  int unread = 0,
  DateTime? at,
}) {
  final c = Conversation(
    id: id,
    peer: id,
    state: state,
    kind: group ? 'group' : 'dm',
    name: group ? 'Team' : null,
  );
  c.unread = unread;
  if (text != null && state != ConversationState.invited) {
    c.addMessage(
      ChatMessage(
        seq: 1,
        mine: mine,
        time: at ?? DateTime(2026, 12, 17, 9, 30),
        text: text,
        sender: sender ?? id,
      ),
    );
  }
  return c;
}

/// Lets an animation finish. A ticker starts on the first frame after a change, so one pump is not
/// enough: pump once to start it, then let it run.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// Taps a filter chip, scrolling the chip row first (on a phone the last chips start off screen).
Future<void> tapChip(WidgetTester tester, String label) async {
  final chip = find.widgetWithText(ChoiceChip, label);
  await tester.ensureVisible(chip);
  await tester.pumpAndSettle();
  await tester.tap(chip);
  await tester.pumpAndSettle();
}

/// A right-click with the mouse on [finder], as a desktop user makes it.
Future<void> secondaryTap(WidgetTester tester, Finder finder) async {
  final gesture = await tester.startGesture(
    tester.getCenter(finder),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await gesture.up();
  await tester.pumpAndSettle();
}

/// The action label inside the row for [title] (a row keeps both swipe panels in the tree).
Finder rowAction(String title, String label) => find.descendant(
  of: find.byWidgetPredicate((w) => w is ChatRow && w.title == title),
  matching: find.text(label),
);

/// A row with fake callbacks, so each test can see which action was asked for.
class _Calls {
  final pin = <String>[];
  final delete = <String>[];
}

Widget _rowHarness(
  _Calls calls, {
  bool typing = false,
  String preview = 'See you at six',
}) {
  final pin = YapMenuAction(
    label: 'Pin',
    icon: Icons.push_pin_outlined,
    onTap: () => calls.pin.add('Bea'),
  );
  final read = YapMenuAction(
    label: 'Mark as read',
    icon: Icons.mark_chat_read_outlined,
    onTap: () {},
  );
  final mute = YapMenuAction(
    label: 'Mute',
    icon: Icons.notifications_off_outlined,
    onTap: () {},
  );
  final delete = YapMenuAction(
    label: 'Delete',
    icon: Icons.delete_outline,
    destructive: true,
    onTap: () => calls.delete.add('Bea'),
  );
  return Scaffold(
    body: ListView(
      children: [
        ChatRow(
          leading: YapAvatar(name: 'Bea', live: typing),
          title: 'Bea',
          preview: preview,
          previewIsTyping: typing,
          time: '09:30',
          unread: 3,
          pinned: true,
          muted: true,
          markedUnread: false,
          delivery: null,
          onTap: () {},
          swipeStart: [pin, read],
          swipeEnd: [mute, delete],
          menu: [
            read,
            pin,
            const YapMenuDivider(),
            mute,
            const YapMenuDivider(),
            delete,
          ],
        ),
      ],
    ),
  );
}

void main() {
  group('helpers (no core)', () {
    test('time on a row: clock today, Yesterday, a weekday, then the date', () {
      expect(listTime(DateTime(2026, 12, 17, 9, 5), _now), '09:05');
      expect(
        listTime(DateTime(2026, 12, 16, 23, 59), _now),
        HomeStrings.yesterday,
      );
      final fiveDaysAgo = DateTime(2026, 12, 12, 10);
      expect(
        listTime(fiveDaysAgo, _now),
        HomeStrings.weekdays[fiveDaysAgo.weekday - 1],
      );
      expect(listTime(DateTime(2026, 11, 13), _now), 'Nov 13');
      expect(listTime(DateTime(2025, 11, 13), _now), 'Nov 13 2025');
    });

    test('previews: mine, attachments, typing, blocked senders, deleted and groups', () {
      expect(chatPreview(_chat('bea', text: 'hi', mine: true)).text, 'You: hi');
      expect(chatPreview(_chat('bea', text: 'hi')).text, 'hi');

      Conversation withFile(String mime, String name, {bool voice = false}) {
        final c = _chat('bea', text: '');
        c.messages.last.attachments = [
          Attachment(
            id: 'a',
            key: _key,
            name: name,
            mime: mime,
            size: 1,
            voice: voice,
          ),
        ];
        return c;
      }

      expect(
        chatPreview(withFile('image/png', 'x.png')).text,
        HomeStrings.photo,
      );
      expect(
        chatPreview(withFile('video/mp4', 'x.mp4')).text,
        HomeStrings.video,
      );
      expect(
        chatPreview(withFile('audio/mp4', 'x.m4a', voice: true)).text,
        HomeStrings.voiceMessage,
      );
      expect(
        chatPreview(withFile('audio/mp4', 'x.m4a')).text,
        HomeStrings.audio,
      );
      expect(
        chatPreview(withFile('application/pdf', 'notes.pdf')).text,
        'notes.pdf',
      );

      final typing = _chat('bea', text: 'old');
      typing.typers['bea'] = LiveDraft(
        sender: 'bea',
        text: '',
        indicator: true,
        seq: 0,
      );
      final p = chatPreview(typing);
      expect(p.typing, isTrue);
      expect(p.text, HomeStrings.typingIndicator);

      final drafting = _chat('bea', text: 'old');
      drafting.typers['bea'] = LiveDraft(
        sender: 'bea',
        text: 'see you',
        indicator: false,
        seq: 0,
      );
      expect(chatPreview(drafting).text, 'see you');

      final c = _chat('bea', text: 'hello');
      c.addMessage(
        ChatMessage(
          seq: 2,
          mine: false,
          time: _now,
          text: 'secret',
          sender: 'mallory',
        ),
      );
      expect(chatPreview(c, blocked: {'mallory'}).text, 'hello');

      final gone = _chat('bea', text: 'hi', mine: true);
      gone.messages.last.retracted = true;
      expect(chatPreview(gone).text, 'You: ${ChatStrings.deleted}');

      final group = _chat('team', text: 'lunch?', sender: 'ana', group: true);
      expect(chatPreview(group).text, 'ana: lunch?');
    });

    test('search matches the name and the newest visible message', () {
      final c = _chat('bea', text: 'Dinner at six');
      expect(matchesSearch(c, 'BE'), isTrue);
      expect(matchesSearch(c, 'dinner'), isTrue);
      expect(matchesSearch(c, 'breakfast'), isFalse);
      expect(matchesSearch(c, '  '), isTrue);
    });
  });

  group('the row', () {
    for (final entry in const {
      'phone 390x844': phone,
      'desktop 1280x800': desktop,
    }.entries) {
      testWidgets(
        'unread count, typing dots and glyphs at ${entry.key}, largest text',
        (tester) async {
          final calls = _Calls();
          await pumpAt(tester, entry.value, _rowHarness(calls, typing: true));
          expect(tester.takeException(), isNull);
          expect(find.text('3'), findsOneWidget, reason: 'unread pill');
          expect(
            find.text(HomeStrings.typingIndicator),
            findsNothing,
            reason: 'the typing row shows the preview',
          );
          expect(find.text('See you at six'), findsOneWidget);
          expect(
            find.bySemanticsLabel(RegExp(HomeStrings.pinnedLabel)),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel(RegExp(HomeStrings.mutedLabel)),
            findsOneWidget,
          );
          expect(
            tester.getSize(find.byType(ChatRow).first).height,
            greaterThanOrEqualTo(chatRowHeight),
          );
        },
      );
    }

    testWidgets('a row marked unread shows a glowing dot, not a count', (
      tester,
    ) async {
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: ChatRow(
            leading: const YapAvatar(name: 'Cal'),
            title: 'Cal',
            preview: 'Lunch',
            markedUnread: true,
            time: '08:00',
          ),
        ),
      );
      expect(
        find.bySemanticsLabel(RegExp(HomeStrings.markedUnreadLabel)),
        findsOneWidget,
      );
      expect(find.byType(PillBadge), findsNothing);
    });

    testWidgets('the typing row shows the dots and the typing text', (
      tester,
    ) async {
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: ChatRow(
            leading: const YapAvatar(name: 'Cal', live: true),
            title: 'Cal',
            preview: HomeStrings.typingIndicator,
            previewIsTyping: true,
          ),
        ),
      );
      expect(find.text(HomeStrings.typingIndicator), findsOneWidget);
      expect(find.byType(GhostDots), findsOneWidget);
    });

    testWidgets('the row menu runs the action it names', (tester) async {
      final calls = _Calls();
      await pumpAt(tester, desktop, _rowHarness(calls));
      await secondaryTap(tester, find.text('Bea'));
      await tester.tap(find.text('Pin').last);
      await tester.pumpAndSettle();
      expect(calls.pin, ['Bea']);
      expect(calls.delete, isEmpty);
    });

    testWidgets(
      'a swipe left on a phone reveals mute and delete; delete calls back',
      (tester) async {
        final calls = _Calls();
        await pumpAt(tester, phone, _rowHarness(calls));
        await tester.drag(find.text('Bea').first, const Offset(-260, 0));
        await settle(tester);
        expect(find.text('Delete'), findsOneWidget);
        await tester.tap(find.text('Delete'));
        await settle(tester);
        expect(calls.delete, ['Bea']);
      },
    );

    testWidgets('a swipe right on a phone reveals pin and read', (
      tester,
    ) async {
      final calls = _Calls();
      await pumpAt(tester, phone, _rowHarness(calls));
      await tester.drag(find.text('Bea').first, const Offset(260, 0));
      await settle(tester);
      expect(find.text('Pin'), findsOneWidget);
      expect(find.text('Mark as read'), findsOneWidget);
      await tester.tap(find.text('Pin'));
      await settle(tester);
      expect(calls.pin, ['Bea']);
    });

    testWidgets('on desktop a drag does not reveal the swipe panels', (
      tester,
    ) async {
      final calls = _Calls();
      await pumpAt(tester, desktop, _rowHarness(calls));
      await tester.drag(find.text('Bea').first, const Offset(-260, 0));
      await settle(tester);
      expect(find.text('Delete'), findsNothing);
    });
  });

  group('the list', () {
    late YapCore core;
    setUpAll(() async {
      core = YapCore(await openBackend());
    });

    YapApp appWith(List<Conversation> chats) {
      final app = YapApp(
        core: core,
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:9',
      );
      app.username = 'alice';
      app.debugSetDevice(1);
      app.debugSetLocalKey(_key);
      app.deleteUndoWindow = const Duration(hours: 1);
      for (final c in chats) {
        app.debugAddConversation(c);
      }
      return app;
    }

    /// Pumps the home screen and lets the list's loading limit pass, so no timer is left running.
    Future<void> pumpHome(
      WidgetTester tester,
      YapApp app,
      Size size, {
      double textScale = largeText,
    }) async {
      await pumpAt(tester, size, HomeScreen(app: app), textScale: textScale);
      await tester.pump(ChatList.loadingLimit + const Duration(seconds: 1));
    }

    List<Conversation> sample() => [
      _chat('bea', text: 'Dinner?', unread: 2, at: DateTime(2026, 12, 17, 14)),
      _chat('cal', text: 'Lunch', mine: true, at: DateTime(2026, 12, 16, 12)),
      _chat('dee', state: ConversationState.invited),
      _chat(
        'team',
        text: 'Standup',
        sender: 'ana',
        group: true,
        at: DateTime(2026, 12, 15, 9),
      ),
    ];

    testWidgets(
      'no chats: a skeleton while loading, then the empty state with one action',
      (tester) async {
        final app = appWith([]);
        await pumpAt(tester, phone, HomeScreen(app: app));
        expect(find.byType(YapSkeletonRow), findsWidgets);
        await tester.pump(ChatList.loadingLimit + const Duration(seconds: 1));
        expect(find.byType(YapSkeletonRow), findsNothing);
        expect(find.text(HomeStrings.emptyTitle), findsOneWidget);
        expect(
          find.widgetWithText(FilledButton, HomeStrings.startAChat),
          findsOneWidget,
        );
        expect(find.byType(FloatingActionButton), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('home rows and filters fit 200 percent text at 360 dp', (tester) async {
      final app = appWith(sample());
      await pumpHome(tester, app, const Size(360, 800), textScale: 2.0);
      expect(find.text(HomeStrings.title), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'the header: large title, account and compose buttons, no floating buttons',
      (tester) async {
        final app = appWith(sample());
        await pumpHome(tester, app, phone);
        expect(find.text(HomeStrings.title), findsOneWidget);
        expect(find.byTooltip(HomeStrings.accountTooltip), findsOneWidget);
        expect(find.byTooltip(HomeStrings.composeTooltip), findsOneWidget);
        expect(find.byType(FloatingActionButton), findsNothing);
        expect(find.text(HomeStrings.messageRequests), findsOneWidget);
        expect(
          find.widgetWithText(ChoiceChip, ChatActionStrings.filterRequests),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('the compose button opens the new message sheet', (
      tester,
    ) async {
      final app = appWith(sample());
      await pumpHome(tester, app, phone);
      await tester.tap(find.byTooltip(HomeStrings.composeTooltip));
      await tester.pumpAndSettle();
      expect(find.text(NewMessageStrings.title), findsOneWidget);
      expect(find.text(NewMessageStrings.toPrefix), findsOneWidget);
      await tester.tap(find.text(NewMessageStrings.cancel));
      await tester.pumpAndSettle();
      expect(find.text(NewMessageStrings.title), findsNothing);
    });

    testWidgets('filters: unread, groups and requests; requests show a count', (
      tester,
    ) async {
      final app = appWith(sample());
      await pumpHome(tester, app, phone);
      expect(find.text('bea'), findsOneWidget);
      expect(find.text('cal'), findsOneWidget);

      await tapChip(tester, ChatActionStrings.filterUnread);
      await tester.pumpAndSettle();
      expect(find.text('bea'), findsOneWidget);
      expect(find.text('cal'), findsNothing);

      await tapChip(tester, ChatActionStrings.filterGroups);
      await tester.pumpAndSettle();
      expect(find.text('Team'), findsOneWidget);
      expect(find.text('bea'), findsNothing);

      await tapChip(tester, ChatActionStrings.filterRequests);
      await tester.pumpAndSettle();
      expect(find.text('dee'), findsOneWidget);
      expect(find.text('bea'), findsNothing);
      expect(find.byTooltip('Accept dee'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an empty unread filter says so', (tester) async {
      final app = appWith([_chat('cal', text: 'Lunch', mine: true)]);
      await pumpHome(tester, app, phone);
      await tapChip(tester, ChatActionStrings.filterUnread);
      await tester.pumpAndSettle();
      expect(find.text(HomeStrings.emptyUnread), findsOneWidget);
    });

    testWidgets(
      'search filters by name and by the last message, and says when nothing matches',
      (tester) async {
        final app = appWith(sample());
        await pumpHome(tester, app, phone);
        await tester.enterText(find.byType(TextField), 'lunch');
        await tester.pumpAndSettle();
        expect(find.text('cal'), findsOneWidget);
        expect(find.text('bea'), findsNothing);

        await tester.enterText(find.byType(TextField), 'zzz');
        await tester.pumpAndSettle();
        expect(find.text(HomeStrings.noSearchResults('zzz')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('pinned chats come first, with a pin glyph', (tester) async {
      final app = appWith(sample());
      await app.pinChat('team');
      await pumpHome(tester, app, phone);
      final teamY = tester.getTopLeft(find.text('Team')).dy;
      final beaY = tester.getTopLeft(find.text('bea')).dy;
      expect(teamY, lessThan(beaY));
      expect(
        find.bySemanticsLabel(RegExp(HomeStrings.pinnedLabel)),
        findsWidgets,
      );
    });

    testWidgets('swipe left on a phone and delete: confirm, toast, undo', (
      tester,
    ) async {
      final app = appWith(sample());
      await pumpHome(tester, app, phone);
      await tester.drag(find.text('bea').first, const Offset(-260, 0));
      await settle(tester);
      // Every row carries its own panel, and bea is the first row.
      await tester.tap(find.text(ChatActionStrings.deleteConfirmAction).first);
      await settle(tester);
      await tester.tap(
        find.widgetWithText(
          FilledButton,
          ChatActionStrings.deleteConfirmAction,
        ),
      );
      await tester.pumpAndSettle();
      expect(app.pendingDelete?.conversationId, 'bea');
      expect(find.text(ChatActionStrings.chatDeleted), findsOneWidget);
      expect(find.text('bea'), findsNothing);

      await tester.tap(find.text(ChatActionStrings.undo));
      await tester.pumpAndSettle();
      expect(app.pendingDelete, isNull);
      expect(find.text('bea'), findsOneWidget);
    });

    testWidgets('the row menu mutes for an hour, and the state records it', (
      tester,
    ) async {
      final app = appWith(sample());
      await pumpHome(tester, app, desktop);
      await secondaryTap(tester, find.text('bea').first);
      await tester.tap(find.text(ChatActionStrings.muteTitle).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(ChatActionStrings.mute1Hour));
      await tester.pumpAndSettle();
      expect(app.isMuted('bea'), isTrue);
      expect(
        find.bySemanticsLabel(RegExp(HomeStrings.mutedLabel)),
        findsOneWidget,
      );
    });

    testWidgets(
      'the wide layout: list pane, a calm detail pane, and the compose button in the header',
      (tester) async {
        final app = appWith(sample());
        await pumpHome(tester, app, desktop);
        expect(find.text(HomeStrings.selectChat), findsOneWidget);
        expect(find.byTooltip(HomeStrings.composeTooltip), findsOneWidget);
        expect(find.byType(FloatingActionButton), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'tapping an unread chat on the wide layout marks it read without a build error',
      (tester) async {
        final app = appWith(sample());
        await pumpHome(tester, app, desktop);
        expect(app.conversation('bea')!.unread, 2);
        await tester.tap(find.text('bea').first);
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(app.conversation('bea')!.unread, 0);
        expect(find.text('Dinner?'), findsWidgets);
        // Let the receipt debounce finish before the test ends.
        await tester.pump(const Duration(seconds: 2));
      },
    );

    testWidgets(
      'swipe actions work for mute, mark read, mark unread and pin, and update the row at once',
      (tester) async {
        final app = appWith(sample());
        await pumpHome(tester, app, phone);

        // Swipe left: Mute, choose 1 hour; the muted glyph appears.
        await tester.drag(find.text('bea').first, const Offset(-260, 0));
        await settle(tester);
        await tester.tap(rowAction('bea', ChatActionStrings.muteTitle));
        await settle(tester);
        await tester.tap(find.text(ChatActionStrings.mute1Hour));
        await tester.pumpAndSettle();
        expect(app.isMuted('bea'), isTrue);
        expect(
          find.bySemanticsLabel(RegExp(HomeStrings.mutedLabel)),
          findsOneWidget,
        );

        // Swipe right: Mark as read clears the count straight away.
        await tester.drag(find.text('bea').first, const Offset(260, 0));
        await settle(tester);
        await tester.tap(rowAction('bea', ChatActionStrings.markRead));
        await settle(tester);
        expect(app.conversation('bea')!.unread, 0);
        expect(find.text('2'), findsNothing);

        // Cal is read already: swipe right offers Mark as unread and shows the dot.
        await tester.drag(find.text('cal').first, const Offset(260, 0));
        await settle(tester);
        await tester.tap(rowAction('cal', ChatActionStrings.markUnread));
        await settle(tester);
        expect(app.settings.prefOf('cal').markedUnread, isTrue);
        expect(
          find.bySemanticsLabel(RegExp(HomeStrings.markedUnreadLabel)),
          findsWidgets,
        );

        // Swipe right again on Bea and pin: the pin glyph and the pinned order update.
        await tester.drag(find.text('bea').first, const Offset(260, 0));
        await settle(tester);
        await tester.tap(rowAction('bea', ChatActionStrings.pin));
        await settle(tester);
        expect(app.settings.prefOf('bea').isPinned, isTrue);
        expect(
          find.bySemanticsLabel(RegExp(HomeStrings.pinnedLabel)),
          findsWidgets,
        );
      },
    );

    testWidgets(
      'a group row swipes to Leave, confirms Leave and delete, and Undo brings it back',
      (tester) async {
        final app = appWith(sample());
        await pumpHome(tester, app, phone);
        await tester.drag(find.text('Team').first, const Offset(-260, 0));
        await settle(tester);
        expect(find.text(HomeStrings.leaveShort), findsOneWidget);
        await tester.tap(find.text(HomeStrings.leaveShort));
        await settle(tester);
        expect(find.text(ChatActionStrings.groupDeleteConfirm), findsOneWidget);
        await tester.tap(
          find.widgetWithText(
            FilledButton,
            ChatActionStrings.groupDeleteAction,
          ),
        );
        await tester.pumpAndSettle();
        expect(app.pendingDelete?.conversationId, 'team');
        expect(find.text(HomeStrings.leaveShort), findsNothing);
        expect(find.text('Team'), findsNothing);
        await tester.tap(find.text(ChatActionStrings.undo));
        await tester.pumpAndSettle();
        expect(app.pendingDelete, isNull);
        expect(find.text('Team'), findsOneWidget);
      },
    );

    testWidgets(
      'the list passes onDeleted through rows and group tiles after deleting',
      (tester) async {
        final app = appWith(sample());
        var deleted = 0;
        await pumpAt(
          tester,
          phone,
          ChatList(
            app: app,
            selectedId: null,
            onOpen: (_) {},
            onDeleted: () => deleted++,
          ),
        );
        await tester.pump(ChatList.loadingLimit + const Duration(seconds: 1));
        await tester.drag(find.text('bea').first, const Offset(-260, 0));
        await settle(tester);
        await tester.tap(rowAction('bea', ChatActionStrings.deleteConfirmAction));
        await settle(tester);
        await tester.tap(
          find.widgetWithText(
            FilledButton,
            ChatActionStrings.deleteConfirmAction,
          ),
        );
        await tester.pumpAndSettle();
        expect(deleted, 1);
        await tester.tap(find.text(ChatActionStrings.undo));
        await tester.pumpAndSettle();

        var left = 0;
        await pumpAt(
          tester,
          phone,
          Scaffold(
            body: GroupChatTile(
              app: app,
              conversation: app.conversation('team')!,
              selected: false,
              onTap: () {},
              onDeleted: () => left++,
            ),
          ),
        );
        await tester.drag(find.text('Team').first, const Offset(-260, 0));
        await settle(tester);
        await tester.tap(find.text(HomeStrings.leaveShort));
        await settle(tester);
        await tester.tap(
          find.widgetWithText(
            FilledButton,
            ChatActionStrings.groupDeleteAction,
          ),
        );
        await tester.pumpAndSettle();
        expect(left, 1);
        await tester.tap(find.text(ChatActionStrings.undo));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'on a narrow desktop window swipes are off and right-click opens the menu at the cursor',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final app = appWith(sample());
        await pumpHome(tester, app, const Size(780, 700));
        expect(find.byType(SwipeRow), findsWidgets);
        await tester.drag(find.text('bea').first, const Offset(-260, 0));
        await settle(tester);
        expect(find.text(ChatActionStrings.deleteConfirmAction), findsNothing);

        await secondaryTap(tester, find.text('bea').first);
        expect(find.text(ChatActionStrings.pin), findsOneWidget);
        await tester.tap(find.text(ChatActionStrings.pin));
        await tester.pumpAndSettle();
        expect(app.settings.prefOf('bea').isPinned, isTrue);

        await secondaryTap(tester, find.text('cal').first);
        await tester.tap(find.text(ChatActionStrings.deleteChat));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(
            FilledButton,
            ChatActionStrings.deleteConfirmAction,
          ),
        );
        await tester.pumpAndSettle();
        expect(app.pendingDelete?.conversationId, 'cal');
        await tester.tap(find.text(ChatActionStrings.undo));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'deleting the open chat on the wide layout clears the detail pane',
      (tester) async {
        final app = appWith(sample());
        await pumpHome(tester, app, desktop);
        await tester.tap(find.text('cal').first);
        await tester.pumpAndSettle();
        expect(find.text(HomeStrings.selectChat), findsNothing);
        await secondaryTap(tester, find.text('cal').first);
        await tester.tap(find.text(ChatActionStrings.deleteChat));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(
            FilledButton,
            ChatActionStrings.deleteConfirmAction,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(HomeStrings.selectChat), findsOneWidget);
        expect(find.text('cal'), findsNothing);
        await tester.tap(find.text(ChatActionStrings.undo));
        await tester.pumpAndSettle();
        // The selection was cleared when the chat was deleted, so undoing does not reopen it.
        expect(find.text(HomeStrings.selectChat), findsOneWidget);
        expect(find.text('cal'), findsOneWidget);
        // Let any receipt debounce finish so no timer is left pending.
        await tester.pump(const Duration(seconds: 2));
      },
    );
  });
}
