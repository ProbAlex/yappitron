// The chat row's menu and the message request menu call the same state as the swipe actions:
// pin, mark read or unread, mute (with its duration sheet), delete with Undo, block (with and
// without the delete), unblock, and leave for a group. The group member rows: block and remove.
// Uses the real core over FFI and a local stand-in for the block routes (see chat_blocking_test.dart).

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/groups/group_info_screen.dart';
import 'package:yappitron/src/ui/home/chat_actions_ui.dart';
import 'package:yappitron/src/ui/strings/chat_actions.dart';
import 'package:yappitron/src/ui/strings/menu.dart';
import 'package:yappitron/src/ui/widgets/action_menu.dart';

import 'ui_test_harness.dart';

/// The server's block list, in memory: block, unblock and the list. Everything else on the API is
/// refused (the tests here do not use it). Real sockets do not run under the widget tester's clock.
class _BlockApi implements ApiClient {
  _BlockApi(this.blocked);
  final Set<String> blocked;

  @override
  Future<void> block(String username) async => blocked.add(username);

  @override
  Future<void> unblock(String username) async => blocked.remove(username);

  @override
  Future<List<String>> blocks() async => blocked.toList();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  group('the chat menu', () {
    const bea = 'bea';
    const team = 'team';
    final key = Uint8List.fromList(List.generate(32, (i) => i + 3));
    final t0 = DateTime(2026, 12, 17, 9);
    final blocked = <String>{};
    late YapApp app;
    late BuildContext ctx;

    /// The app, with the in-memory block list.
    Future<void> start(WidgetTester tester) async {
      blocked.clear();
      app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://127.0.0.1:9')..api = _BlockApi(blocked);
      app.username = 'alice';
      app.debugSetDevice(1);
      app.debugSetLocalKey(key);
      app.deleteUndoWindow = const Duration(hours: 1);
      // A delete waits out its undo window on a timer; end the test with nothing pending.
      addTearDown(() {
        if (app.pendingDelete != null) app.undoDeleteChat();
      });
      for (final id in [bea, team]) {
        final c = Conversation(id: id, peer: id, state: ConversationState.joined, kind: id == team ? 'group' : 'dm');
        c.addMessage(ChatMessage(seq: 1, mine: false, time: t0, text: 'hi', sender: id));
        app.debugAddConversation(c);
      }
    }

    /// Pumps a phone-sized scaffold and keeps its context, for the helpers that need one.
    Future<void> pump(WidgetTester tester) async {
      await start(tester);
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox();
            },
          ),
        ),
      );
    }

    YapMenuAction action(List<YapMenuEntry> entries, String label) =>
        entries.whereType<YapMenuAction>().firstWhere((a) => a.label == label, orElse: () => throw StateError(label));

    List<String> labels(List<YapMenuEntry> entries) => [
      for (final e in entries)
        if (e is YapMenuAction) e.label,
    ];

    testWidgets('pin and unpin move the state, the same as the swipe', (tester) async {
      await pump(tester);
      var acts = chatActions(ctx, app, app.conversation(bea)!);
      action(acts.menu, ChatActionStrings.pin).onTap();
      await tester.pump();
      expect(app.settings.prefOf(bea).isPinned, isTrue);

      acts = chatActions(ctx, app, app.conversation(bea)!);
      action(acts.menu, ChatActionStrings.unpin).onTap();
      await tester.pump();
      expect(app.settings.prefOf(bea).isPinned, isFalse);
    });

    testWidgets('mark as unread sets the marked dot; the mute entry asks for a duration first', (tester) async {
      await pump(tester);
      var acts = chatActions(ctx, app, app.conversation(bea)!);
      action(acts.menu, ChatActionStrings.markUnread).onTap();
      await tester.pump();
      expect(app.settings.prefOf(bea).markedUnread, isTrue);

      acts = chatActions(ctx, app, app.conversation(bea)!);
      action(acts.menu, ChatActionStrings.muteTitle).onTap();
      await tester.pumpAndSettle();
      expect(app.isMuted(bea), isFalse, reason: 'nothing muted until a duration is chosen');
      await tester.tap(find.text(ChatActionStrings.mute1Hour));
      await tester.pumpAndSettle();
      expect(app.isMuted(bea), isTrue);

      acts = chatActions(ctx, app, app.conversation(bea)!);
      action(acts.menu, ChatActionStrings.unmute).onTap();
      await tester.pump();
      expect(app.isMuted(bea), isFalse);
    });

    testWidgets('delete chat asks first, then hides the chat with an Undo that brings it back', (tester) async {
      await pump(tester);
      final acts = chatActions(ctx, app, app.conversation(bea)!);
      action(acts.menu, ChatActionStrings.deleteChat).onTap();
      await tester.pumpAndSettle();
      expect(app.pendingDelete, isNull, reason: 'not before the confirm');
      await tester.tap(find.text(ChatActionStrings.deleteConfirmAction).last);
      await tester.pumpAndSettle();
      expect(app.pendingDelete?.conversationId, bea);
      expect(find.text(ChatActionStrings.chatDeleted), findsOneWidget);
      await tester.tap(find.text(ChatActionStrings.undo));
      await tester.pumpAndSettle();
      expect(app.pendingDelete, isNull);
    });

    testWidgets('block asks, then blocks the person and offers Undo that unblocks', (tester) async {
      await pump(tester);
      final acts = chatActions(ctx, app, app.conversation(bea)!);
      action(acts.menu, ChatActionStrings.blockAction).onTap();
      await tester.pumpAndSettle();
      expect(app.isBlocked(bea), isFalse);
      expect(find.text(ChatActionStrings.blockAndDeleteAction), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, ChatActionStrings.blockAction));
      await tester.pumpAndSettle();
      expect(app.isBlocked(bea), isTrue);
      expect(find.text(ChatActionStrings.blockedToast(bea)), findsOneWidget);
      expect(app.pendingDelete, isNull, reason: 'a plain block keeps the chat');

      await tester.tap(find.text(ChatActionStrings.undo));
      await tester.pumpAndSettle();
      expect(app.isBlocked(bea), isFalse);
    });

    testWidgets('block and delete blocks the person and deletes the chat, with Undo for the delete', (tester) async {
      await pump(tester);
      final acts = chatActions(ctx, app, app.conversation(bea)!);
      action(acts.menu, ChatActionStrings.blockAction).onTap();
      await tester.pumpAndSettle();
      await tester.tap(find.text(ChatActionStrings.blockAndDeleteAction));
      await tester.pumpAndSettle();
      expect(app.isBlocked(bea), isTrue);
      expect(app.pendingDelete?.conversationId, bea);
      expect(find.text(ChatActionStrings.chatDeleted), findsOneWidget);
    });

    testWidgets('a blocked person offers Unblock in the same place, and it unblocks', (tester) async {
      await pump(tester);
      await app.blockUser(bea);
      final acts = chatActions(ctx, app, app.conversation(bea)!);
      expect(labels(acts.menu), contains(ChatActionStrings.unblock));
      expect(labels(acts.menu), isNot(contains(ChatActionStrings.blockAction)));
      action(acts.menu, ChatActionStrings.unblock).onTap();
      await tester.pumpAndSettle();
      expect(app.isBlocked(bea), isFalse);
      expect(find.text(ChatActionStrings.unblockedToast(bea)), findsOneWidget);
    });

    testWidgets('a group has Leave group, not Block, and leaving deletes the group chat', (tester) async {
      await pump(tester);
      final acts = chatActions(ctx, app, app.conversation(team)!);
      expect(labels(acts.menu), contains(ChatActionStrings.leaveGroup));
      expect(labels(acts.menu), isNot(contains(ChatActionStrings.blockAction)));
      action(acts.menu, ChatActionStrings.leaveGroup).onTap();
      await tester.pumpAndSettle();
      await tester.tap(find.text(ChatActionStrings.groupDeleteAction));
      await tester.pumpAndSettle();
      expect(app.pendingDelete?.conversationId, team);
    });

    testWidgets('the swipe panels use the same actions: start pin and read, end mute and delete', (tester) async {
      await pump(tester);
      final acts = chatActions(ctx, app, app.conversation(bea)!);
      expect(acts.swipeStart.map((a) => a.label), [ChatActionStrings.pin, ChatActionStrings.markUnread]);
      expect(acts.swipeEnd.map((a) => a.label), [ChatActionStrings.muteTitle, ChatActionStrings.deleteConfirmAction]);
      acts.swipeStart.first.onTap();
      await tester.pump();
      expect(app.settings.prefOf(bea).isPinned, isTrue);
    });
  });

  group('the group member menu', () {
    testWidgets('a member can be messaged, blocked; the creator can also remove', (tester) async {
      final blocked = <String>{};
      final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://127.0.0.1:9')..api = _BlockApi(blocked);
      app.username = 'alice';
      app.debugSetDevice(1);
      app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 5)));
      app.debugAddConversation(
        Conversation(
          id: 'g1',
          peer: 'bob',
          state: ConversationState.joined,
          kind: 'group',
          name: 'Crew',
          creator: 'alice',
          members: [
            GroupMember(username: 'alice', state: 'joined'),
            GroupMember(username: 'bob', state: 'joined'),
          ],
        ),
      );

      await pumpAt(tester, phone, GroupInfoScreen(app: app, conversationId: 'g1'));
      await tester.longPress(find.widgetWithText(ListTile, 'bob'));
      await tester.pumpAndSettle();
      expect(find.text(MenuStrings.message), findsOneWidget);
      expect(find.text(MenuStrings.removeFromGroup), findsOneWidget);

      await tester.tap(find.text(ChatActionStrings.blockAction).last);
      await tester.pumpAndSettle();
      // Only Block and Cancel: a group member has no direct chat to delete.
      expect(find.text(ChatActionStrings.blockAndDeleteAction), findsNothing);
      await tester.tap(find.widgetWithText(FilledButton, ChatActionStrings.blockAction));
      await tester.pumpAndSettle();
      expect(app.isBlocked('bob'), isTrue);
    });
  });
}
