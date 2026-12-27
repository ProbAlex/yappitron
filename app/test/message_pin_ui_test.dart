// Widget tests for pinned messages and tappable links in message text. Run with:
//   flutter test test/message_pin_ui_test.dart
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
import 'package:yappitron/src/ui/chat/chat_header.dart';
import 'package:yappitron/src/ui/chat/chat_timeline.dart';
import 'package:yappitron/src/ui/chat/message_bubble.dart';
import 'package:yappitron/src/ui/chat/message_list.dart';
import 'package:yappitron/src/ui/chat/message_menu.dart';
import 'package:yappitron/src/ui/chat/pinned_messages_sheet.dart';
import 'package:yappitron/src/ui/chat_screen.dart';
import 'package:yappitron/src/ui/media/links.dart';
import 'package:yappitron/src/ui/strings/media.dart';
import 'package:yappitron/src/ui/strings/pins.dart';
import 'package:yappitron/src/ui/theme/bubble_cluster.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/widgets/action_menu.dart';

import 'ui_test_harness.dart';

class _NoCore implements CoreBackend {
  @override
  Uint8List call(Uint8List request) => throw StateError('no core in this test');

  @override
  Future<Uint8List> callAsync(Uint8List request) async => call(request);
}

class _FakeActions implements ChatActions {
  final scrolled = <int>[];
  final replies = <ChatMessage>[];
  final edits = <ChatMessage>[];
  final reactions = <(ChatMessage, String)>[];

  @override
  void startReply(ChatMessage m) => replies.add(m);
  @override
  void startEdit(ChatMessage m) => edits.add(m);
  @override
  void scrollToSeq(int seq) => scrolled.add(seq);
  @override
  void react(ChatMessage m, String emoji) => reactions.add((m, emoji));
}

class _PinApi implements ApiClient {
  final posts = <({Uint8List data, bool notify})>[];
  int _seq = 100;
  bool fail = false;

  @override
  Future<int> postMessage(
    String id,
    int kind,
    Uint8List data, {
    bool notify = false,
    int? baseSeq,
  }) async {
    if (fail) throw ApiException(503, 'Server down');
    posts.add((data: data, notify: notify));
    return _seq++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

YapApp _app({YapCore? core}) {
  final app = YapApp(
    core: core ?? YapCore(_NoCore()),
    store: MemoryStore(),
    serverUrl: 'http://127.0.0.1:9',
  );
  app.username = 'me';
  return app;
}

final _t0 = DateTime(2026, 12, 17, 9);

ChatMessage _msg(
  int seq, {
  String text = 'hello',
  String sender = 'bob',
  bool mine = false,
  DateTime? at,
}) => ChatMessage(
  seq: seq,
  mine: mine,
  time: at ?? _t0.add(Duration(seconds: seq)),
  text: text,
  sender: sender,
);

void main() {
  group('LinkText', () {
    late List<Uri> launched;
    setUp(() {
      launched = [];
      launchExternal = (url) async {
        launched.add(url);
        return true;
      };
    });
    tearDown(() {
      launchExternal = (url) => throw StateError('not replaced');
    });

    testWidgets('a link in message text is tappable and opens without confirmation when off', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(
        tester,
        phone,
        const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: LinkText(
              'look at https://example.com/path now',
              confirmLinks: false,
              selectable: false,
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('https://example.com/path'), findsOneWidget);
      handle.dispose();
      await tester.tap(find.text('https://example.com/path'));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()), ['https://example.com/path']);
      expect(find.text(MediaStrings.openLinkTitle('example.com')), findsNothing);
    });

    testWidgets('with confirmation on, the dialog shows the host and Open launches it', (tester) async {
      await pumpAt(
        tester,
        phone,
        const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: LinkText(
              'read https://example.com/path thanks',
              confirmLinks: true,
              selectable: false,
            ),
          ),
        ),
      );
      await tester.tap(find.text('https://example.com/path'));
      await tester.pumpAndSettle();
      expect(find.text(MediaStrings.openLinkTitle('example.com')), findsOneWidget);
      expect(find.text(MediaStrings.openLinkBody), findsOneWidget);
      expect(launched, isEmpty);

      // Cancel leaves without launching.
      await tester.tap(find.widgetWithText(TextButton, MediaStrings.cancel));
      await tester.pumpAndSettle();
      expect(launched, isEmpty);
      expect(find.text(MediaStrings.openLinkTitle('example.com')), findsNothing);

      // Open launches the exact address.
      await tester.tap(find.text('https://example.com/path'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, MediaStrings.openHost('example.com')));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()), ['https://example.com/path']);
    });

    testWidgets('a link can be activated from the keyboard', (tester) async {
      await pumpAt(
        tester,
        phone,
        const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: LinkText(
              'keyboard https://example.com/path',
              confirmLinks: false,
              selectable: false,
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()), ['https://example.com/path']);
    });

    testWidgets('a tappable link sits inline with the rest of the message and keeps wrapping', (tester) async {
      await pumpAt(
        tester,
        phoneSmall,
        const Scaffold(
          body: SizedBox(
            width: 220,
            child: LinkText(
              'a long sentence before https://example.com/path and a long sentence after it',
              confirmLinks: false,
              selectable: false,
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('https://example.com/path'), findsOneWidget);
    });
  });

  group('pinned messages UI', () {
    testWidgets('the bar shows sender and preview, taps jump, and the count opens the sheet', (tester) async {
      final app = _app();
      final c = Conversation(
        id: 'c1',
        peer: 'bob',
        state: ConversationState.joined,
        messages: [
          _msg(1, text: 'older message', sender: 'bob'),
          _msg(2, text: 'newest message', sender: 'cy'),
        ],
      );
      c.recordPin(1, controlSeq: 10, on: true);
      c.recordPin(2, controlSeq: 11, on: true);
      app.debugAddConversation(c);
      final actions = _FakeActions();
      await pumpAt(
        tester,
        phone,
        ChatActionsScope(
          actions: actions,
          child: Scaffold(
            body: Column(
              children: [
                PinnedMessagesBar(
                  app: app,
                  conversation: c,
                  messages: app.pinnedMessages('c1'),
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('cy'), findsOneWidget);
      expect(find.text('newest message'), findsOneWidget);
      expect(find.text(PinStrings.count(2)), findsOneWidget);
      expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);

      // Tapping the bar jumps to its (newest) message, including near its top and bottom edges.
      await tester.tap(find.text('newest message'));
      await tester.pump();
      expect(actions.scrolled, [2]);
      final barRect = tester.getRect(find.byType(PinnedMessagesBar));
      actions.scrolled.clear();
      await tester.tapAt(Offset(barRect.left + 24, barRect.top + 2));
      await tester.pump();
      expect(actions.scrolled, [2]);
      actions.scrolled.clear();
      await tester.tapAt(Offset(barRect.left + 24, barRect.bottom - 2));
      await tester.pump();
      expect(actions.scrolled, [2]);

      // The count button opens the sheet listing every pin, with an unpin action per row.
      await tester.tap(find.text(PinStrings.count(2)));
      await tester.pumpAndSettle();
      expect(find.text(PinStrings.pinnedMessages), findsOneWidget);
      expect(find.text('newest message'), findsWidgets);
      expect(find.text('older message'), findsOneWidget);
      expect(
        find.byTooltip(PinStrings.unpinFrom('cy', 'newest message')),
        findsOneWidget,
      );
      expect(
        find.byTooltip(PinStrings.unpinFrom('bob', 'older message')),
        findsOneWidget,
      );

      // Tapping a row closes the sheet and jumps to that message.
      await tester.tap(find.text('older message'));
      await tester.pumpAndSettle();
      expect(find.text(PinStrings.pinnedMessages), findsNothing);
      expect(actions.scrolled, [2, 1]);
    });

    testWidgets('a single pin shows no count button and fits at 200% text', (tester) async {
      final app = _app();
      final c = Conversation(
        id: 'c1',
        peer: 'bob',
        state: ConversationState.joined,
        messages: [_msg(1, text: 'only one pinned message with a reasonably long line')],
      );
      c.recordPin(1, controlSeq: 10, on: true);
      app.debugAddConversation(c);
      final actions = _FakeActions();
      await pumpAt(
        tester,
        phoneSmall,
        ChatActionsScope(
          actions: actions,
          child: Scaffold(
            body: Column(
              children: [
                PinnedMessagesBar(
                  app: app,
                  conversation: c,
                  messages: app.pinnedMessages('c1'),
                ),
              ],
            ),
          ),
        ),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      expect(find.text(PinStrings.count(1)), findsNothing);
      expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);
      await tester.tap(find.text('only one pinned message with a reasonably long line'));
      await tester.pump();
      expect(actions.scrolled, [1]);
    });

    testWidgets('a pinned message shows the pin mark in the bubble without changing its label', (tester) async {
      final handle = tester.ensureSemantics();
      final app = _app();
      final c = Conversation(
        id: 'c1',
        peer: 'bob',
        state: ConversationState.joined,
      );
      final m = _msg(1, text: 'keep this one', sender: 'bob');
      c.addMessage(m);
      c.recordPin(1, controlSeq: 10, on: true);
      app.debugAddConversation(c);
      final actions = _FakeActions();
      await pumpAt(
        tester,
        phone,
        ChatActionsScope(
          actions: actions,
          child: Scaffold(
            body: MessageRow(
              app: app,
              conversation: c,
              entry: MessageEntry(
                message: m,
                position: BubblePosition.single,
                showName: true,
                showAvatar: true,
                lastInRun: false,
              ),
              columnWidth: 360,
              highlighted: false,
              replyTo: null,
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('They said: keep this one'), findsOneWidget);
      expect(find.bySemanticsLabel(PinStrings.pinned), findsOneWidget);
      expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a pinned media-only message from someone else shows the pin mark', (tester) async {
      final handle = tester.ensureSemantics();
      final app = _app();
      final c = Conversation(
        id: 'c1',
        peer: 'bob',
        state: ConversationState.joined,
      );
      final m = ChatMessage(
        seq: 1,
        mine: false,
        time: _t0,
        text: '',
        sender: 'bob',
        attachments: [
          Attachment(
            id: 'blob-1',
            key: Uint8List(32),
            name: 'report.pdf',
            mime: 'application/pdf',
            size: 12,
          ),
        ],
      );
      c.addMessage(m);
      c.recordPin(1, controlSeq: 10, on: true);
      app.debugAddConversation(c);
      final actions = _FakeActions();
      await pumpAt(
        tester,
        phone,
        ChatActionsScope(
          actions: actions,
          child: Scaffold(
            body: MessageRow(
              app: app,
              conversation: c,
              entry: MessageEntry(
                message: m,
                position: BubblePosition.single,
                showName: true,
                showAvatar: true,
                lastInRun: true,
              ),
              columnWidth: 360,
              highlighted: false,
              replyTo: null,
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel(PinStrings.pinned), findsOneWidget);
      expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);
      handle.dispose();
    });

    testWidgets('the bar waits for the measured header and list padding includes it', (tester) async {
      final app = _app();
      final c = Conversation(
        id: 'c1',
        peer: 'bob',
        state: ConversationState.joined,
        messages: [_msg(1, text: 'pinned message', sender: 'bob')],
      );
      c.recordPin(1, controlSeq: 10, on: true);
      app.debugAddConversation(c);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = phone;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: yapTheme(Brightness.light),
          debugShowCheckedModeBanner: false,
          home: ChatScreen(app: app, conversationId: 'c1'),
        ),
      );
      // First frame: the header is not measured yet, so no bar is drawn at top 0 and the list
      // padding does not include the bar yet.
      expect(find.byType(PinnedMessagesBar), findsNothing);
      expect(tester.widget<ChatMessageList>(find.byType(ChatMessageList)).topPadding, 0);

      // After the header measurement frame, the bar sits right under the header and the list
      // reserves its height.
      await tester.pump();
      expect(find.byType(PinnedMessagesBar), findsOneWidget);
      final header = tester.getRect(find.byType(ChatHeader));
      final bar = tester.getRect(find.byType(PinnedMessagesBar));
      expect(bar.top, closeTo(header.bottom, 0.01));
      expect(
        tester.widget<ChatMessageList>(find.byType(ChatMessageList)).topPadding,
        closeTo(header.height + kPinnedBarHeight, 0.01),
      );
      // Let the receipt debounce timer finish.
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('message menu pin action', () {
    late YapCore core;
    setUpAll(() async {
      core = YapCore(await openBackend());
    });

    testWidgets('the menu offers Pin message then Unpin message and sends the control', (tester) async {
      const id = '00000000-0000-4000-8000-0000000000f2';
      final gid = uuidBytes(id);
      final alice = core.deviceNew('alice/a');
      final bob = core.deviceNew('bob/b');
      core.convCreate(alice, gid);
      final added = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
      core.convJoin(bob, added.welcome);

      final api = _PinApi();
      final app = _app(core: core);
      app.api = api;
      app.username = 'alice';
      app.debugSetDevice(alice);
      app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 5)));
      final c = Conversation(
        id: id,
        peer: 'bob',
        state: ConversationState.joined,
        messages: [_msg(42, text: 'pin me', sender: 'bob')],
      );
      app.debugAddConversation(c);
      final m = c.messageAt(42)!;
      final actions = _FakeActions();
      late BuildContext ctx;
      await pumpAt(
        tester,
        phone,
        ChatActionsScope(
          actions: actions,
          child: Scaffold(
            body: Builder(
              builder: (context) {
                ctx = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );

      YapMenuAction action(List<YapMenuEntry> entries, String label) => entries
          .whereType<YapMenuAction>()
          .firstWhere((a) => a.label == label);

      var entries = messageMenu(ctx, app, c, m);
      expect(
        [for (final e in entries) if (e is YapMenuAction) e.label],
        contains(PinStrings.pin),
      );
      expect(
        [for (final e in entries) if (e is YapMenuAction) e.label],
        isNot(contains(PinStrings.unpin)),
      );
      action(entries, PinStrings.pin).onTap();
      for (var i = 0; i < 4 && api.posts.isEmpty; i++) {
        await tester.pump();
      }
      expect(api.posts, hasLength(1));
      expect(m.pinned, isTrue);
      expect(app.pinnedMessages(id).map((x) => x.seq), [42]);

      entries = messageMenu(ctx, app, c, m);
      expect(
        [for (final e in entries) if (e is YapMenuAction) e.label],
        contains(PinStrings.unpin),
      );
      expect(
        [for (final e in entries) if (e is YapMenuAction) e.label],
        isNot(contains(PinStrings.pin)),
      );
      action(entries, PinStrings.unpin).onTap();
      for (var i = 0; i < 4 && api.posts.length < 2; i++) {
        await tester.pump();
      }
      expect(api.posts, hasLength(2));
      expect(m.pinned, isFalse);
      expect(app.pinnedMessages(id), isEmpty);
    });
  });

  group('pinned messages sheet actions', () {
    late YapCore core;
    setUpAll(() async {
      core = YapCore(await openBackend());
    });

    Future<({YapApp app, Conversation c, _PinApi api, String id})> ready({
      int pins = 2,
      bool fail = false,
    }) async {
      final id = newUuid();
      final gid = uuidBytes(id);
      final tag = id.substring(0, 8);
      final alice = core.deviceNew('alice/$tag');
      final bob = core.deviceNew('bob/$tag');
      core.convCreate(alice, gid);
      final added = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
      core.convJoin(bob, added.welcome);
      final api = _PinApi()..fail = fail;
      final app = _app(core: core);
      app.api = api;
      app.username = 'alice';
      app.debugSetDevice(alice);
      app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 5)));
      final c = Conversation(
        id: id,
        peer: 'bob',
        state: ConversationState.joined,
        messages: [
          _msg(10, text: 'first pin', sender: 'bob'),
          if (pins > 1) _msg(11, text: 'second pin', sender: 'bob'),
        ],
      );
      c.recordPin(10, controlSeq: 20, on: true);
      if (pins > 1) c.recordPin(11, controlSeq: 21, on: true);
      app.debugAddConversation(c);
      return (app: app, c: c, api: api, id: id);
    }

    Future<void> pumpBar(WidgetTester tester, YapApp app, Conversation c) async {
      final actions = _FakeActions();
      await pumpAt(
        tester,
        phone,
        ChatActionsScope(
          actions: actions,
          child: Scaffold(
            body: ListenableBuilder(
              listenable: app,
              builder: (context, _) {
                final pins = app.pinnedMessages(c.id);
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (pins.isNotEmpty)
                      PinnedMessagesBar(
                        app: app,
                        conversation: c,
                        messages: pins,
                      ),
                    Text('pins:${pins.length}'),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }

    testWidgets('unpinning from the sheet removes the pin and closes when the last one goes', (tester) async {
      final r = await ready();
      await pumpBar(tester, r.app, r.c);
      await tester.tap(find.text(PinStrings.count(2)));
      await tester.pumpAndSettle();
      expect(find.text(PinStrings.pinnedMessages), findsOneWidget);
      final unpinSecond = find.byTooltip(PinStrings.unpinFrom('bob', 'second pin'));
      final unpinFirst = find.byTooltip(PinStrings.unpinFrom('bob', 'first pin'));
      expect(unpinSecond, findsOneWidget);
      expect(unpinFirst, findsOneWidget);

      // Remove the newest pin.
      await tester.tap(unpinSecond);
      for (var i = 0; i < 6 && r.api.posts.isEmpty; i++) {
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(r.api.posts, hasLength(1));
      expect(r.app.pinnedMessages(r.id).map((m) => m.seq), [10]);
      expect(find.text('pins:1'), findsOneWidget);
      expect(find.text(PinStrings.count(2)), findsNothing);
      expect(find.text(PinStrings.pinnedMessages), findsOneWidget);
      expect(unpinSecond, findsNothing);
      expect(unpinFirst, findsOneWidget);

      // Remove the last pin: the sheet closes and the bar disappears.
      await tester.tap(unpinFirst);
      for (var i = 0; i < 6 && r.api.posts.length < 2; i++) {
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(r.api.posts, hasLength(2));
      expect(r.app.pinnedMessages(r.id), isEmpty);
      expect(find.text('pins:0'), findsOneWidget);
      expect(find.text(PinStrings.pinnedMessages), findsNothing);
      expect(find.byIcon(Icons.push_pin_rounded), findsNothing);
    });

    testWidgets('an unpin that fails keeps the pin, keeps the sheet open and shows the error', (tester) async {
      final r = await ready(fail: true);
      await pumpBar(tester, r.app, r.c);
      await tester.tap(find.text(PinStrings.count(2)));
      await tester.pumpAndSettle();
      final unpinSecond = find.byTooltip(PinStrings.unpinFrom('bob', 'second pin'));
      final unpinFirst = find.byTooltip(PinStrings.unpinFrom('bob', 'first pin'));
      await tester.tap(unpinSecond);
      for (var i = 0; i < 6 && find.text('Server down').evaluate().isEmpty; i++) {
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Server down'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(r.app.pinnedMessages(r.id).length, 2);
      expect(find.text(PinStrings.pinnedMessages), findsOneWidget);
      expect(unpinSecond, findsOneWidget);
      expect(unpinFirst, findsOneWidget);
      expect(find.text('pins:2'), findsOneWidget);
    });
  });
}
