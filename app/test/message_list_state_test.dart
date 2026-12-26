// The chat message list: rows are wrapped in RepaintBoundary and keep their state when a new
// message is inserted at the bottom, and the list reserves room for an overlay such as the Undo
// pill. Run with: YAP_NATIVE_LIB=... flutter test test/message_list_state_test.dart
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/chat/chat_timeline.dart';
import 'package:yappitron/src/ui/chat/message_list.dart';
import 'package:yappitron/src/ui/theme/bubble_cluster.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/widgets/action_menu.dart';

import 'ui_test_harness.dart';

late YapCore _core;

final _day = DateTime(2026, 12, 16, 9);

ChatMessage _message(int seq, String text) => ChatMessage(
  seq: seq,
  mine: false,
  time: _day.add(Duration(seconds: seq)),
  text: text,
  sender: 'bob',
);

MessageEntry _entry(ChatMessage m) => MessageEntry(
  message: m,
  position: BubblePosition.single,
  showName: false,
  showAvatar: false,
  lastInRun: true,
);

YapApp _appWith(Conversation c) {
  final app = YapApp(
    core: _core,
    store: MemoryStore(),
    serverUrl: 'http://127.0.0.1:9',
  );
  app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 3)));
  app.username = 'me';
  app.debugAddConversation(c);
  return app;
}

void main() {
  setUpAll(() async {
    _core = YapCore(await openBackend());
  });

  testWidgets(
    'rows are wrapped in RepaintBoundary and keep state when a message is inserted at the bottom',
    (tester) async {
      final first = _message(1, 'first');
      final second = _message(2, 'second');
      final third = _message(3, 'third');
      final conversation = Conversation(
        id: 'c1',
        peer: 'bob',
        state: ConversationState.joined,
        kind: 'dm',
        messages: [first, second],
      );
      final app = _appWith(conversation);
      final entries = <TimelineEntry>[_entry(first), _entry(second)];
      final controller = ScrollController();
      addTearDown(controller.dispose);
      late StateSetter update;
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return ChatMessageList(
                app: app,
                conversation: conversation,
                controller: controller,
                entries: entries,
                topPadding: 0,
                highlightSeq: null,
                enterSeqs: const {},
                crossfadeSeqs: const {},
                replyTarget: (seq) => conversation.messageAt(seq),
                onRetry: (_) {},
              );
            },
          ),
        ),
      );

      for (final text in ['first', 'second']) {
        final anchor = find.ancestor(
          of: find.text(text),
          matching: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_RowAnchor',
          ),
        );
        expect(anchor, findsOneWidget);
        expect(
          find.descendant(of: anchor, matching: find.byType(RepaintBoundary)),
          findsOneWidget,
          reason: 'the row for "$text" has its own repaint boundary',
        );
      }

      Finder targetFor(String text) => find.ancestor(
        of: find.text(text),
        matching: find.byType(YapMenuTarget),
      );
      final firstState = tester.state<State<YapMenuTarget>>(targetFor('first'));
      final secondState = tester.state<State<YapMenuTarget>>(
        targetFor('second'),
      );

      // The newest row is index 0 in the reversed list: adding at the bottom inserts at index 0.
      conversation.addMessage(third);
      update(() => entries.add(_entry(third)));
      await tester.pump();

      expect(find.text('third'), findsOneWidget);
      expect(
        identical(
          tester.state<State<YapMenuTarget>>(targetFor('first')),
          firstState,
        ),
        isTrue,
        reason: 'the existing row keeps its State when the list inserts a row above it',
      );
      expect(
        identical(
          tester.state<State<YapMenuTarget>>(targetFor('second')),
          secondState,
        ),
        isTrue,
        reason: 'the next existing row keeps its State too',
      );
    },
  );

  testWidgets(
    'bottomPadding adds room under the newest row for the Undo pill',
    (tester) async {
      final first = _message(1, 'first');
      final conversation = Conversation(
        id: 'c1',
        peer: 'bob',
        state: ConversationState.joined,
        kind: 'dm',
        messages: [first],
      );
      final app = _appWith(conversation);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: ChatMessageList(
            app: app,
            conversation: conversation,
            controller: controller,
            entries: [_entry(first)],
            topPadding: 0,
            highlightSeq: null,
            enterSeqs: const {},
            crossfadeSeqs: const {},
            replyTarget: (seq) => conversation.messageAt(seq),
            onRetry: (_) {},
            bottomPadding: 56,
          ),
        ),
      );
      final list = tester.widget<ListView>(find.byType(ListView));
      final padding = list.padding! as EdgeInsets;
      expect(padding.bottom, YapSpace.md + 56);
    },
  );

  testWidgets(
    'row keeps child state when enter animation ends and highlight toggles',
    (tester) async {
      final first = _message(1, 'hello video');
      final conversation = Conversation(
        id: 'c1',
        peer: 'bob',
        state: ConversationState.joined,
        kind: 'dm',
        messages: [first],
      );
      final app = _appWith(conversation);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      var enterSeqs = <int>{1};
      int? highlightSeq;
      late StateSetter update;
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return ChatMessageList(
                app: app,
                conversation: conversation,
                controller: controller,
                entries: [_entry(first)],
                topPadding: 0,
                highlightSeq: highlightSeq,
                enterSeqs: enterSeqs,
                crossfadeSeqs: const {},
                replyTarget: (seq) => conversation.messageAt(seq),
                onRetry: (_) {},
              );
            },
          ),
        ),
      );

      Finder target() => find.ancestor(
        of: find.text('hello video'),
        matching: find.byType(YapMenuTarget),
      );
      final initialState = tester.state<State<YapMenuTarget>>(target());

      // Enter animation finishes and enterSeqs clears (spring -> none).
      await tester.pumpAndSettle();
      update(() => enterSeqs = const {});
      await tester.pump();
      expect(
        identical(tester.state<State<YapMenuTarget>>(target()), initialState),
        isTrue,
        reason: 'clearing enterSeqs must not unmount row descendants',
      );

      // Highlight toggles on and then off.
      update(() => highlightSeq = 1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        identical(tester.state<State<YapMenuTarget>>(target()), initialState),
        isTrue,
        reason: 'turning highlight on must not unmount row descendants',
      );
      update(() => highlightSeq = null);
      await tester.pumpAndSettle();
      expect(
        identical(tester.state<State<YapMenuTarget>>(target()), initialState),
        isTrue,
        reason: 'turning highlight off must not unmount row descendants',
      );
    },
  );
}
