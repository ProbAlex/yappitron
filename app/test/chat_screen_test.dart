// The conversation screen: grouped bubbles, day chips, the unread divider, replies, reactions,
// edited and deleted messages, typing (ghost bubble, dots, off), the composer's modes, the failed
// send, the states (loading, empty, request) and the layout at phone, desktop and large text.
// Run with: flutter test test/chat_screen_test.dart
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/chat/chat_controller.dart';
import 'package:yappitron/src/ui/chat/chat_banners.dart';
import 'package:yappitron/src/ui/chat/chat_timeline.dart';
import 'package:yappitron/src/ui/chat/composer.dart';
import 'package:yappitron/src/ui/chat/message_bubble.dart';
import 'package:yappitron/src/ui/chat_screen.dart';
import 'package:yappitron/src/ui/strings/chat.dart';
import 'package:yappitron/src/ui/strings/menu.dart';
import 'package:yappitron/src/ui/theme/bubble_cluster.dart';
import 'package:yappitron/src/ui/theme/ghost_bubble.dart';
import 'package:yappitron/src/ui/theme/widgets.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

import 'ui_test_harness.dart';

late YapCore _core;

final _day = DateTime(2026, 12, 16, 9);

ChatMessage _msg(
  int seq, {
  String text = 'hello',
  bool mine = false,
  String sender = 'bob',
  DateTime? at,
  int? rp,
  bool edited = false,
  bool retracted = false,
  Map<String, String>? reactions,
}) => ChatMessage(
  seq: seq,
  mine: mine,
  time: at ?? _day.add(Duration(seconds: seq)),
  text: text,
  sender: mine ? 'me' : sender,
  rp: rp,
  edited: edited,
  retracted: retracted,
  reactions: reactions,
);

Conversation _chat({
  bool group = false,
  List<ChatMessage>? messages,
  int unread = 0,
  int lastSeq = 0,
  ConversationState state = ConversationState.joined,
}) {
  final c = Conversation(
    id: 'c1',
    peer: group ? 'ana, bo' : 'bob',
    state: state,
    kind: group ? 'group' : 'dm',
    messages: messages,
    lastSeq: lastSeq,
  );
  c.unread = unread;
  return c;
}

YapApp _bareApp() {
  final app = YapApp(
    core: _core,
    store: MemoryStore(),
    serverUrl: 'http://127.0.0.1:9',
  );
  app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 3)));
  app.username = 'me';
  return app;
}

YapApp _appWith(Conversation c) {
  final app = _bareApp();
  app.debugAddConversation(c);
  return app;
}

/// Pumps the screen, then lets the receipt timer (1.5 s) run out so no timer is left pending.
/// Returns the semantics handle: the test disposes it at its end (the tree is checked after the body).
Future<SemanticsHandle> _show(
  WidgetTester tester,
  Size size,
  Widget home, {
  Brightness brightness = Brightness.light,
  ThemeMode mode = ThemeMode.light,
  double textScale = largeText,
}) async {
  final semantics = tester.ensureSemantics();
  await pumpAt(tester, size, home, brightness: brightness, mode: mode, textScale: textScale);
  await tester.pump(const Duration(seconds: 2));
  return semantics;
}

MessageEntry _entry(
  ChatMessage m, {
  BubblePosition position = BubblePosition.single,
  bool last = true,
}) => MessageEntry(
  message: m,
  position: position,
  showName: false,
  showAvatar: false,
  lastInRun: last,
);

void main() {
  setUpAll(() async {
    _core = YapCore(await openBackend());
  });

  group('timeline rules', () {
    test('a run is one sender within three minutes, on one day', () {
      final a = _msg(1, at: _day);
      expect(
        continuesRun(a, _msg(2, at: _day.add(const Duration(minutes: 2)))),
        isTrue,
      );
      expect(
        continuesRun(a, _msg(3, at: _day.add(const Duration(minutes: 4)))),
        isFalse,
      );
      expect(continuesRun(a, _msg(4, sender: 'ana', at: _day)), isFalse);
      expect(continuesRun(a, _msg(5, mine: true, at: _day)), isFalse);
      expect(
        continuesRun(
          _msg(6, mine: true, at: _day),
          _msg(7, mine: true, at: _day),
        ),
        isTrue,
      );
      expect(
        continuesRun(
          _msg(10, at: DateTime(2026, 12, 16, 23, 59)),
          _msg(11, at: DateTime(2026, 12, 17, 0, 0)),
        ),
        isFalse,
      );
    });

    test('bubbles get first, middle, last and single positions', () {
      final ms = [
        _msg(1, at: _day),
        _msg(2, at: _day.add(const Duration(seconds: 10))),
        _msg(3, at: _day.add(const Duration(seconds: 20))),
        _msg(4, sender: 'ana', at: _day.add(const Duration(seconds: 30))),
      ];
      expect(
        [for (var i = 0; i < ms.length; i++) runPosition(ms, i)],
        [
          BubblePosition.first,
          BubblePosition.middle,
          BubblePosition.last,
          BubblePosition.single,
        ],
      );
    });

    test('day chips: today, yesterday, a weekday, then the date', () {
      final now = DateTime(2026, 12, 17, 12);
      expect(dayLabelFor(DateTime(2026, 12, 17, 1), now), 'Today');
      expect(dayLabelFor(DateTime(2026, 12, 16, 23), now), 'Yesterday');
      expect(dayLabelFor(DateTime(2026, 12, 12), now), 'Saturday');
      expect(dayLabelFor(DateTime(2026, 11, 3), now), 'Nov 3');
      expect(dayLabelFor(DateTime(2025, 11, 3), now), 'Nov 3, 2025');
    });

    test(
      'the first unread message is the one the count reaches, counting back',
      () {
        final ms = [
          _msg(1),
          _msg(2, mine: true),
          _msg(3),
          _msg(4),
          _msg(5, mine: true),
        ];
        expect(firstUnreadSeq(ms, 0), isNull);
        expect(firstUnreadSeq(ms, 1), 4);
        expect(firstUnreadSeq(ms, 2), 3);
        expect(firstUnreadSeq(ms, 9), 1);
      },
    );

    test('reactions count per emoji; tapping my own removes it', () {
      expect(reactionCounts({'ana': '👍', 'bob': '👍', 'cyd': '❤'}), {
        '👍': 2,
        '❤': 1,
      });
      final m = _msg(1, reactions: {'me': '👍'});
      expect(nextReaction(m, '👍', 'me'), isNull);
      expect(nextReaction(m, '❤', 'me'), '❤');
      expect(nextReaction(m, '👍', 'ana'), '👍');
    });

    test('blocked senders are left out of the visible messages', () {
      final all = [_msg(1, sender: 'ana'), _msg(2, sender: 'bob')];
      expect(visibleMessages(all, (m) => m.sender == 'ana').map((m) => m.seq), [
        2,
      ]);
    });

    test('the timeline puts day chips, the divider, then typers, in order', () {
      final ms = [
        _msg(1, at: _day),
        _msg(2, at: _day.add(const Duration(seconds: 1))),
      ];
      final entries = buildTimeline(
        visible: ms,
        isGroup: false,
        firstUnread: 2,
        unread: 1,
        typers: const [
          TyperEntry(
            name: 'bob',
            text: 'ok',
            indicator: false,
            showName: false,
          ),
        ],
        failed: const [],
        dayLabel: (_) => 'Today',
      );
      expect(entries.map((e) => e.runtimeType).toList(), [
        DayEntry,
        MessageEntry,
        UnreadEntry,
        MessageEntry,
        TyperEntry,
      ]);
    });
  });

  testWidgets(
    'a conversation shows day chips, grouped bubbles and the new messages divider',
    (tester) async {
      final c = _chat(
        unread: 2,
        messages: [
          _msg(1, at: _day),
          _msg(
            2,
            text: 'second line',
            at: _day.add(const Duration(seconds: 20)),
          ),
          _msg(3, mine: true, at: _day.add(const Duration(minutes: 1))),
        ],
      );
      final sem = await _show(
        tester,
        phone,
        ChatScreen(app: _appWith(c), conversationId: c.id),
      );
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel(RegExp('They said: hello')), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('They said: second line')),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel(RegExp('You said: hello')), findsOneWidget);
      expect(find.text('Dec 16'), findsWidgets);
      expect(find.text('2 new messages'), findsOneWidget);
      sem.dispose();
    },
  );

  testWidgets('a reply quotes the original, and a missing original says so', (
    tester,
  ) async {
    final c = _chat(
      messages: [
        _msg(1, text: 'lunch?'),
        _msg(2, mine: true, text: 'yes', rp: 1),
        _msg(3, text: 'answer', rp: 99),
      ],
    );
    final sem = await _show(
      tester,
      phone,
      ChatScreen(app: _appWith(c), conversationId: c.id),
    );
    expect(
      find.bySemanticsLabel(RegExp('Replying to bob: lunch')),
      findsOneWidget,
    );
    expect(find.text(ChatStrings.originalGone), findsOneWidget);
    sem.dispose();
  });

  test(
    'a quote line is the text, "Photo" for a picture, or "Message deleted"',
    () {
      expect(quoteLine(_msg(2, text: 'hi')), 'hi');
      expect(
        quoteLine(_msg(3, text: '', retracted: true)),
        ChatStrings.deleted,
      );
    },
  );

  testWidgets(
    'edited and deleted messages read as edited and as a quiet deleted line',
    (tester) async {
      final c = _chat(
        messages: [
          _msg(1, text: 'fixed', edited: true),
          _msg(2, sender: 'ana', text: '', retracted: true),
        ],
      );
      final sem = await _show(
        tester,
        phone,
        ChatScreen(app: _appWith(c), conversationId: c.id),
      );
      expect(find.textContaining(ChatStrings.edited), findsOneWidget);
      expect(find.text(ChatStrings.deleted), findsOneWidget);
      sem.dispose();
    },
  );

  testWidgets(
    'a reaction chip reports the tap to the screen actions, with my own toggled off',
    (tester) async {
      final calls = <String>[];
      final m = _msg(
        1,
        text: 'nice',
        mine: true,
        reactions: {'ana': '👍', 'me': '👍', 'bob': '❤'},
      );
      final sem = await _show(
        tester,
        phone,
        ChatActionsScope(
          actions: _FakeActions(calls),
          child: Scaffold(
            body: ListView(
              children: [
                MessageRow(
                  app: _bareApp(),
                  conversation: _chat(messages: [m]),
                  entry: _entry(m),
                  columnWidth: 390,
                  highlighted: false,
                  replyTo: null,
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.bySemanticsLabel('👍, 2, yours'), findsOneWidget);
      expect(find.bySemanticsLabel('❤, 1'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('❤, 1'));
      await tester.pump();
      expect(calls, ['react 1 ❤']);
      sem.dispose();
    },
  );

  testWidgets(
    'a live preview shows the words in a ghost bubble, with the name in groups',
    (tester) async {
      final c = _chat(group: true, messages: [_msg(1, text: 'hi')]);
      c.typers['ana'] = LiveDraft(
        sender: 'ana',
        text: 'are you the',
        indicator: false,
        seq: 1,
      );
      final sem = await _show(
        tester,
        phone,
        ChatScreen(app: _appWith(c), conversationId: c.id),
      );
      expect(find.byType(GhostBubble), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('is typing: are you the')),
        findsOneWidget,
      );
      expect(find.text('ana'), findsWidgets);
      sem.dispose();
    },
  );

  testWidgets(
    'indicator mode shows only the dots, and nothing once they stop',
    (tester) async {
      final c = _chat(messages: [_msg(1)]);
      final app = _appWith(c);
      c.typers['bob'] = LiveDraft(
        sender: 'bob',
        text: '',
        indicator: true,
        seq: 1,
      );
      final sem = await _show(
        tester,
        phone,
        ChatScreen(app: app, conversationId: c.id),
      );
      expect(find.byType(GhostDots), findsOneWidget);
      expect(find.byType(GhostBubble), findsNothing);
      c.typers.clear();
      app.notifyListeners();
      await tester.pump();
      expect(find.byType(GhostDots), findsNothing);
      sem.dispose();
    },
  );

  testWidgets('my message text uses the readable on-bubble colour', (tester) async {
    final c = _chat(messages: [_msg(1, mine: true, text: 'readable message')]);
    final sem = await _show(tester, phone, ChatScreen(app: _appWith(c), conversationId: c.id));
    final text = find.text('readable message');
    expect(tester.widget<Text>(text).style?.color, tester.element(text).yap.onBubbleMine);
    sem.dispose();
  });

  testWidgets('long press on a message opens its actions and Reply quotes the message', (tester) async {
    final c = _chat(messages: [_msg(1, text: 'meet for lunch?')]);
    final sem = await _show(tester, phone, ChatScreen(app: _appWith(c), conversationId: c.id));
    await tester.longPress(find.text('meet for lunch?'));
    await tester.pumpAndSettle();
    expect(find.text(MenuStrings.reply), findsOneWidget);
    expect(find.text(MenuStrings.copyText), findsOneWidget);
    expect(find.text(MenuStrings.deleteForMe), findsOneWidget);
    expect(find.text(MenuStrings.deleteForEveryone), findsNothing);
    await tester.tap(find.text(MenuStrings.reply));
    await tester.pumpAndSettle();
    expect(find.text(ChatStrings.replyingTo('bob')), findsOneWidget);
    sem.dispose();
  });

  testWidgets('the reply bar and the edit bar, with their cancel buttons', (
    tester,
  ) async {
    final sem = await _show(
      tester,
      phone,
      Scaffold(
        body: Column(
          children: [
            _ComposerHarness(replyTo: _msg(1, text: 'lunch?')),
            _ComposerHarness(editing: _msg(2, mine: true, text: 'typo')),
          ],
        ),
      ),
    );
    expect(find.text('Replying to bob'), findsOneWidget);
    expect(find.text(ChatStrings.editingMessage), findsOneWidget);
    expect(find.byTooltip(ChatStrings.cancelEdit), findsOneWidget);
    expect(find.byTooltip(ChatStrings.cancelReply), findsOneWidget);
    sem.dispose();
  });

  testWidgets('the send button appears only with something to send', (
    tester,
  ) async {
    final controller = TextEditingController();
    final sem = await _show(
      tester,
      phone,
      Scaffold(body: _ComposerHarness(controller: controller)),
    );
    expect(find.bySemanticsLabel(ChatStrings.sendTooltip), findsNothing);
    controller.text = 'hi';
    await tester.pump();
    expect(find.bySemanticsLabel(ChatStrings.sendTooltip), findsOneWidget);
    sem.dispose();
  });

  testWidgets('Enter keeps the text with a plain error when the send fails', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final controller = TextEditingController(text: 'hi there');
    final sem = await _show(
      tester,
      phone,
      Scaffold(body: _ComposerHarness(controller: controller)),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    controller.selection = TextSelection.collapsed(
      offset: controller.text.length,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(controller.text, 'hi there');
    expect(find.text(ChatStrings.couldNotSend), findsOneWidget);
    sem.dispose();
  });

  testWidgets('Enter sends, clears the field, and keeps focus', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final me = _core.deviceNew('enter/me');
    final bob = _core.deviceNew('enter/bob');
    addTearDown(() {
      _core.deviceFree(me);
      _core.deviceFree(bob);
    });
    final convId = newUuid();
    final gid = uuidBytes(convId);
    _core.convCreate(me, gid);
    final added = _core.convAddMembers(me, gid, [_core.keyPackage(bob)]);
    _core.convJoin(bob, added.welcome);
    final api = _SendApi();
    final app = YapApp(
      core: _core,
      store: MemoryStore(),
      serverUrl: 'http://127.0.0.1:9',
    )..api = api;
    app.debugSetDevice(me);
    await app.debugActAs('me');
    final c = Conversation(
      id: convId,
      peer: 'bob',
      state: ConversationState.joined,
    );
    app.debugAddConversation(c);
    final controller = TextEditingController(text: 'hi there');
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    final sem = await _show(
      tester,
      phone,
      Scaffold(
        body: _ComposerHarness(
          app: app,
          conversation: c,
          controller: controller,
          focus: focus,
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    controller.selection = TextSelection.collapsed(
      offset: controller.text.length,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.posts, [convId]);
    expect(controller.text, isEmpty);
    expect(focus.hasFocus, isTrue);
    expect(find.text(ChatStrings.couldNotSend), findsNothing);
    sem.dispose();
  });

  testWidgets('the Sent pill offers Undo', (tester) async {
    var undone = false;
    final sem = await _show(
      tester,
      phone,
      Scaffold(body: UndoPill(onUndo: () => undone = true)),
    );
    expect(find.text(ChatStrings.sentToast), findsOneWidget);
    await tester.tap(find.text(ChatStrings.undo));
    expect(undone, isTrue);
    sem.dispose();
  });

  testWidgets('a message that did not send says so, with Retry', (
    tester,
  ) async {
    var retried = false;
    final sem = await _show(
      tester,
      phone,
      Scaffold(
        body: FailedRow(text: 'lost', onRetry: () => retried = true),
      ),
    );
    expect(find.text(ChatStrings.notSent), findsOneWidget);
    await tester.tap(find.text(ChatStrings.retry));
    expect(retried, isTrue);
    sem.dispose();
  });

  testWidgets(
    'a group shows the sender of each run, and an avatar beside the last bubble',
    (tester) async {
      final c = _chat(
        group: true,
        messages: [
          _msg(1, sender: 'ana', at: _day),
          _msg(2, sender: 'ana', at: _day.add(const Duration(seconds: 5))),
          _msg(3, sender: 'bob', at: _day.add(const Duration(seconds: 9))),
        ],
      );
      final sem = await _show(
        tester,
        phone,
        ChatScreen(app: _appWith(c), conversationId: c.id),
      );
      expect(find.text('ana'), findsWidgets);
      expect(find.text('bob'), findsWidgets);
      expect(find.byType(YapAvatar), findsWidgets);
      sem.dispose();
    },
  );

  testWidgets(
    'an empty chat says to say hello; a chat still loading shows the skeleton',
    (tester) async {
      final empty = _chat(messages: const []);
      final sem = await _show(
        tester,
        phone,
        ChatScreen(app: _appWith(empty), conversationId: empty.id),
      );
      expect(find.text(ChatStrings.emptyChat), findsOneWidget);
      sem.dispose();

      final loading = _chat(messages: const [], lastSeq: 5);
      final sem2 = await _show(
        tester,
        phone,
        ChatScreen(app: _appWith(loading), conversationId: loading.id),
      );
      expect(find.byType(ChatSkeleton), findsOneWidget);
      sem2.dispose();
    },
  );

  testWidgets('a request from someone new shows Accept, Decline and Block', (
    tester,
  ) async {
    final c = _chat(messages: [_msg(1)], state: ConversationState.invited);
    final sem = await _show(
      tester,
      phone,
      ChatScreen(app: _appWith(c), conversationId: c.id),
    );
    expect(find.text(ChatStrings.accept), findsOneWidget);
    expect(find.text(ChatStrings.decline), findsOneWidget);
    expect(find.text(ChatStrings.block), findsOneWidget);
    sem.dispose();
  });

  testWidgets(
    'the back button is there on a phone, and not in the wide layout',
    (tester) async {
      final c = _chat(messages: [_msg(1)]);
      final sem = await _show(
        tester,
        phone,
        ChatScreen(app: _appWith(c), conversationId: c.id),
      );
      expect(find.byTooltip(ChatStrings.back), findsOneWidget);
      final sem2 = await _show(
        tester,
        desktop,
        ChatScreen(app: _appWith(c), conversationId: c.id, embedded: true),
      );
      expect(find.byTooltip(ChatStrings.back), findsNothing);
      sem.dispose();
      sem2.dispose();
    },
  );

  for (final size in [phone, desktop, phoneSmall]) {
    testWidgets(
      'a long group lays out at ${size.width.toInt()} wide, large text, dark',
      (tester) async {
        final c = _chat(
          group: true,
          unread: 3,
          messages: [
            for (var i = 1; i <= 30; i++)
              _msg(
                i,
                mine: i.isEven,
                sender: i % 3 == 0 ? 'ana' : 'bob',
                text:
                    'a longer line of text number $i that wraps over more than one line on a phone',
                at: _day.add(Duration(minutes: i * 2)),
              ),
          ],
        );
        c.typers['cyd'] = LiveDraft(
          sender: 'cyd',
          text: 'almost there',
          indicator: false,
          seq: 40,
        );
        final sem = await _show(
          tester,
          size,
          ChatScreen(
            app: _appWith(c),
            conversationId: c.id,
            embedded: size == desktop,
          ),
          brightness: Brightness.dark,
          mode: ThemeMode.dark,
          textScale: 2.0,
        );
        expect(tester.takeException(), isNull);
        sem.dispose();
      },
    );
  }

  testWidgets(
    'scrolled up, the jump button shows, and it is hidden at the bottom',
    (tester) async {
      final c = _chat(
        messages: [
          for (var i = 1; i <= 40; i++)
            _msg(i, at: _day.add(Duration(minutes: i * 5))),
        ],
      );
      final sem = await _show(
        tester,
        phone,
        ChatScreen(app: _appWith(c), conversationId: c.id),
      );
      final opacity = find.byType(AnimatedOpacity).first;
      expect(tester.widget<AnimatedOpacity>(opacity).opacity, 0);
      await tester.drag(find.byType(ListView).first, const Offset(0, 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<AnimatedOpacity>(opacity).opacity, 1);
      sem.dispose();
    },
  );

  testWidgets('with reduce motion on, a new row is there at once', (
    tester,
  ) async {
    final m = _msg(1);
    final sem = await _show(
      tester,
      phone,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Scaffold(
          body: ListView(
            children: [
              MessageRow(
                app: _bareApp(),
                conversation: _chat(messages: [m]),
                entry: _entry(m),
                columnWidth: 390,
                highlighted: false,
                replyTo: null,
                animate: EnterMotion.spring,
              ),
            ],
          ),
        ),
      ),
    );
    final fade = tester.widget<FadeTransition>(find.byType(FadeTransition).first);
    expect(fade.opacity.value, 1);
    sem.dispose();
  });
}

class _SendApi implements ApiClient {
  int _seq = 0;
  final posts = <String>[];

  @override
  Future<int> postMessage(String id, int kind, Uint8List data, {bool notify = false, int? baseSeq}) async {
    posts.add(id);
    return ++_seq;
  }

  @override
  Future<void> deleteBlob(String id) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ComposerHarness extends StatelessWidget {
  const _ComposerHarness({
    this.replyTo,
    this.editing,
    this.controller,
    this.app,
    this.conversation,
    this.focus,
  });
  final ChatMessage? replyTo;
  final ChatMessage? editing;
  final TextEditingController? controller;
  final YapApp? app;
  final Conversation? conversation;
  final FocusNode? focus;

  @override
  Widget build(BuildContext context) {
    final c = conversation ?? _chat(messages: const []);
    return ChatComposer(
      app: app ?? _bareApp(),
      conversation: c,
      controller: controller ?? TextEditingController(),
      focus: focus ?? FocusNode(),
      enabled: true,
      hint: 'Message bob',
      replyTo: replyTo,
      editing: editing,
      onCancelReply: () {},
      onCancelEdit: () {},
      onChanged: (String _) {},
      onFailed: (String text, int? seq) {},
      onSentUndoable: (int seq) {},
    );
  }
}

class _FakeActions implements ChatActions {
  _FakeActions(this.calls);
  final List<String> calls;

  @override
  void react(ChatMessage m, String emoji) => calls.add('react ${m.seq} $emoji');

  @override
  void scrollToSeq(int seq) => calls.add('scroll $seq');

  @override
  void startEdit(ChatMessage m) => calls.add('edit ${m.seq}');

  @override
  void startReply(ChatMessage m) => calls.add('reply ${m.seq}');
}
