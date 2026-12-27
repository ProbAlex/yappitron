// Wave-2 V5 chat UX tests:
// - Always opening to latest (offset = 0), conversation switching, async history hydration
// - 0ms optimistic instant send, burst texting, no enter replay on graduation, undo & retry
// - Keyboard focus stability on chat touch & clean teardown on back navigation
// - Native Android keyboard GIF/sticker insertion (contentInsertionConfiguration)
// - Reply/Edit bar zero borderRadius assertion errors
// - ChatHeader typing indicator (no draft duplication) and 36dp avatar
// - PinnedMessagesBar without IntrinsicHeight and keyboard-clamped sheet
// - Multi-tab conflict banner & takeover
// - MessageList non-oscillating _seek() and single RepaintBoundary per row
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/data/tab_lock.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/attachments.dart';
import 'package:yappitron/src/ui/chat/chat_header.dart';
import 'package:yappitron/src/ui/chat/chat_timeline.dart';
import 'package:yappitron/src/ui/chat/composer.dart';
import 'package:yappitron/src/ui/chat/message_bubble.dart';
import 'package:yappitron/src/ui/chat/message_list.dart';
import 'package:yappitron/src/ui/chat/pinned_messages_sheet.dart';
import 'package:yappitron/src/ui/chat_screen.dart';
import 'package:yappitron/src/ui/home/chat_list.dart';
import 'package:yappitron/src/ui/receipts/receipt_ticks.dart';
import 'package:yappitron/src/ui/strings/chat.dart';
import 'package:yappitron/src/ui/strings/groups.dart';
import 'package:yappitron/src/ui/strings/pins.dart';
import 'package:yappitron/src/ui/theme/bubble_cluster.dart';
import 'package:yappitron/src/ui/theme/glow_send_button.dart';
import 'package:yappitron/src/ui/theme/widgets.dart';

import 'ui_test_harness.dart';

/// Minimal valid 1x1 GIF89a bytes.
final _gifBytes = base64Decode(
  'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
);

class _FakeApi implements ApiClient {
  int _seq = 100;
  final posts = <({String conv, Uint8List data})>[];
  bool failPosts = false;
  Completer<void>? postGate;
  final List<Completer<void>> postGates = [];
  Completer<void>? postStarted;

  @override
  Future<int> postMessage(
    String id,
    int kind,
    Uint8List data, {
    bool notify = false,
    int? baseSeq,
  }) async {
    final started = postStarted;
    if (started != null && !started.isCompleted) started.complete();
    final gate = postGates.isNotEmpty ? postGates.removeAt(0) : postGate;
    if (gate != null) await gate.future;
    if (failPosts) throw ApiException(503, 'Temporary outage');
    posts.add((conv: id, data: data));
    return ++_seq;
  }

  @override
  Future<void> deleteBlob(String id) async {}

  @override
  Future<void> deleteArchive(String conversationId, List<int> seqs) async {}

  @override
  Future<void> putArchive(
    String conversationId,
    List<({int seq, Uint8List data})> entries,
  ) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _GatedStore extends MemoryStore {
  Completer<void>? readGate;

  @override
  Future<Uint8List?> getBytes(String key) async {
    final gate = readGate;
    if (gate != null && key.startsWith('msgs.')) {
      await gate.future;
    }
    return super.getBytes(key);
  }
}

class _ConflictTabLock implements TabLock {
  void Function()? _onLost;
  int takeOverCalls = 0;

  @override
  Future<bool> acquire(String user, {required void Function() onLost}) async {
    _onLost = onLost;
    return false;
  }

  void triggerLost() => _onLost?.call();

  @override
  Future<bool> takeOver(String user, {required void Function() onLost}) async {
    takeOverCalls++;
    _onLost = onLost;
    return true;
  }

  @override
  Future<void> release() async {}

  @override
  void dispose() {}
}

late YapCore _core;
late int _alice;
late int _bob;

final _t0 = DateTime(2026, 12, 16, 9);

ChatMessage _msg(
  int seq, {
  String text = 'hello',
  bool mine = false,
  String sender = 'bob',
  DateTime? at,
  String? localId,
  MessageSendStatus sendStatus = MessageSendStatus.sent,
  String? sendError,
}) => ChatMessage(
  seq: seq,
  mine: mine,
  time: at ?? _t0.add(Duration(seconds: seq)),
  text: text,
  sender: mine ? 'alice' : sender,
  localId: localId,
  sendStatus: sendStatus,
  sendError: sendError,
);

Future<({YapApp app, Conversation conv, _FakeApi api, String convId})> _readyChat({
  List<ChatMessage>? messages,
  int unread = 0,
  bool messagesLoaded = true,
  bool group = false,
  TabLock? tabLock,
  LocalStore? store,
}) async {
  final convId = newUuid();
  final gid = uuidBytes(convId);
  _core.convCreate(_alice, gid);
  final added = _core.convAddMembers(_alice, gid, [_core.keyPackage(_bob)]);
  _core.convJoin(_bob, added.welcome);

  final api = _FakeApi();
  final app = YapApp(
    core: _core,
    store: store ?? MemoryStore(),
    serverUrl: 'http://127.0.0.1:9',
    tabLock: tabLock,
  )..api = api;
  app.debugSetDevice(_alice);
  await app.debugActAs('alice');

  final conv = Conversation(
    id: convId,
    peer: group ? 'bob, cy' : 'bob',
    state: ConversationState.joined,
    kind: group ? 'group' : 'dm',
    messages: messages,
  )
    ..unread = unread
    ..messagesLoaded = messagesLoaded;
  app.debugAddConversation(conv);
  return (app: app, conv: conv, api: api, convId: convId);
}

void main() {
  setUpAll(() async {
    _core = YapCore(await openBackend());
    _alice = _core.deviceNew('v5/alice');
    _bob = _core.deviceNew('v5/bob');
  });

  tearDownAll(() {
    _core.deviceFree(_alice);
    _core.deviceFree(_bob);
  });

  group('buildTimeline pending & failed clustering', () {
    test('sending pending messages join the active outgoing bubble run', () {
      final confirmed = _msg(1, mine: true, text: 'first', at: _t0);
      final pending = _msg(
        -1,
        mine: true,
        text: 'second',
        at: _t0.add(const Duration(seconds: 10)),
        localId: 'loc-1',
        sendStatus: MessageSendStatus.sending,
      );
      final entries = buildTimeline(
        visible: [confirmed],
        pending: [pending],
        isGroup: false,
        firstUnread: null,
        unread: 0,
        typers: const [],
        failed: const [],
        dayLabel: (_) => 'Today',
      );
      final msgs = entries.whereType<MessageEntry>().toList();
      expect(msgs, hasLength(2));
      expect(msgs[0].position, BubblePosition.first);
      expect(msgs[0].lastInRun, isFalse);
      expect(msgs[1].position, BubblePosition.last);
      expect(msgs[1].lastInRun, isTrue);
      expect(msgs[1].message.localId, 'loc-1');
    });

    test('failed pending messages emit FailedEntry with localId and error', () {
      final failed = _msg(
        -2,
        mine: true,
        text: 'oops',
        at: _t0,
        localId: 'loc-2',
        sendStatus: MessageSendStatus.failed,
        sendError: 'Network offline',
      );
      final entries = buildTimeline(
        visible: const [],
        pending: [failed],
        isGroup: false,
        firstUnread: null,
        unread: 0,
        typers: const [],
        failed: const [],
        dayLabel: (_) => 'Today',
      );
      final f = entries.whereType<FailedEntry>().single;
      expect(f.localId, 'loc-2');
      expect(f.text, 'oops');
      expect(f.error, 'Network offline');
    });
  });

  group('ChatScreen scroll-to-latest & hydration', () {
    testWidgets('always opens at offset 0 even with many unread messages', (tester) async {
      final msgs = [
        for (var i = 1; i <= 30; i++)
          _msg(i, text: 'line $i', at: _t0.add(Duration(minutes: i * 4))),
      ];
      final r = await _readyChat(messages: msgs, unread: 15);
      await pumpAt(tester, phone, ChatScreen(app: r.app, conversationId: r.convId));
      await tester.pump(const Duration(seconds: 2));

      final list = tester.widget<ListView>(find.byType(ListView).first);
      expect(list.controller!.offset, 0);
      expect(find.text('line 30'), findsOneWidget);
    });

    testWidgets('switching conversations resets scroll to 0 and clears jump button', (tester) async {
      final msgsA = [
        for (var i = 1; i <= 30; i++)
          _msg(i, text: 'chat A $i', at: _t0.add(Duration(minutes: i * 4))),
      ];
      final msgsB = [
        for (var i = 1; i <= 30; i++)
          _msg(i, text: 'chat B $i', at: _t0.add(Duration(minutes: i * 4))),
      ];
      final r = await _readyChat(messages: msgsA);
      final convBId = newUuid();
      final convB = Conversation(
        id: convBId,
        peer: 'cy',
        state: ConversationState.joined,
        messages: msgsB,
      );
      r.app.debugAddConversation(convB);

      String activeId = r.convId;
      late StateSetter setHostState;
      await pumpAt(
        tester,
        phone,
        StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return ChatScreen(app: r.app, conversationId: activeId);
          },
        ),
      );
      await tester.pump(const Duration(seconds: 2));

      // Scroll up in chat A.
      await tester.drag(find.byType(ListView).first, const Offset(0, 600));
      await tester.pump(const Duration(milliseconds: 300));
      final listBefore = tester.widget<ListView>(find.byType(ListView).first);
      expect(listBefore.controller!.offset, greaterThan(240));

      // Switch to chat B.
      setHostState(() => activeId = convBId);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      final listAfter = tester.widget<ListView>(find.byType(ListView).first);
      expect(listAfter.controller!.offset, 0);
      expect(find.text('chat B 30'), findsOneWidget);
      final jumpOpacity = tester.widget<AnimatedOpacity>(
        find.byType(AnimatedOpacity).first,
      );
      expect(jumpOpacity.opacity, 0);
    });

    testWidgets('async history hydration seeds seen keys without spring animation storm', (tester) async {
      final store = _GatedStore()..readGate = Completer<void>();
      final r = await _readyChat(
        messages: const [],
        messagesLoaded: false,
        store: store,
      );
      final key = await store.secretKey('local.alice');
      final hist = [
        for (var i = 1; i <= 5; i++)
          _msg(i, text: 'hist $i', at: _t0.add(Duration(minutes: i))).toJson(),
      ];
      r.conv.messagePages.add(0);
      await store.putBytes(
        'msgs.alice.${r.convId}.p0',
        _core.vaultSeal(
          key,
          'msgs:alice:${r.convId}:p0',
          Uint8List.fromList(utf8.encode(jsonEncode(hist))),
        ),
      );

      await pumpAt(tester, phone, ChatScreen(app: r.app, conversationId: r.convId));
      await tester.pump();
      expect(r.conv.messagesLoaded, isFalse);

      // Release gated vault read so ensureMessagesLoaded hydrates history asynchronously.
      await tester.runAsync(() async {
        store.readGate!.complete();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      expect(r.conv.messagesLoaded, isTrue);
      final list = tester.widget<ChatMessageList>(find.byType(ChatMessageList));
      expect(list.enterSeqs, isEmpty);
      expect(find.text('hist 5'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('0ms optimistic instant send, undo, retry', () {
    testWidgets('burst sends clear immediately at 0ms, keep element on graduation, and allow undo', (tester) async {
      final r = await _readyChat(messages: [_msg(1, text: 'hi')]);
      r.api.postGate = Completer<void>();

      await pumpAt(tester, phone, ChatScreen(app: r.app, conversationId: r.convId));
      await tester.pump(const Duration(seconds: 2));

      // Burst 1: field clears immediately at 0ms even while postMessage is gated.
      await tester.enterText(find.byType(TextField), 'burst one');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await tester.pump();

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isEmpty);
      expect(find.text('burst one'), findsOneWidget);
      expect(find.byType(UndoPill), findsOneWidget);
      expect(r.conv.pendingMessages, hasLength(1));

      // Capture element of pending MessageRow before server confirms.
      final pendingRowFinder = find.byWidgetPredicate(
        (w) => w is MessageRow && w.entry.message.text == 'burst one',
      );
      expect(pendingRowFinder, findsOneWidget);
      final pendingElement = tester.element(pendingRowFinder);

      // Burst 2 while Burst 1 is still in flight: zero blocking!
      await tester.enterText(find.byType(TextField), 'burst two');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await tester.pump();

      expect(field.controller!.text, isEmpty);
      expect(find.text('burst two'), findsOneWidget);
      expect(r.conv.pendingMessages, hasLength(2));

      // Release network gate: both graduate from pending -> confirmed.
      r.api.postGate!.complete();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }

      expect(r.conv.pendingMessages, isEmpty);
      expect(r.api.posts, hasLength(2));
      // Same element preserved via localId key, and no enter animation replay!
      expect(tester.element(pendingRowFinder), same(pendingElement));
      final list = tester.widget<ChatMessageList>(find.byType(ChatMessageList));
      expect(list.enterSeqs, isEmpty);

      // Wait out undo timer cleanly.
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('failed optimistic send renders FailedRow and Retry resends it', (tester) async {
      final r = await _readyChat(messages: [_msg(1, text: 'hi')]);
      r.api.failPosts = true;

      await pumpAt(tester, phone, ChatScreen(app: r.app, conversationId: r.convId));
      await tester.pump(const Duration(seconds: 2));

      await tester.enterText(find.byType(TextField), 'try again');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }

      expect(find.text('Temporary outage'), findsOneWidget);
      expect(find.text(ChatStrings.retry), findsOneWidget);

      // Server recovers; tap Retry.
      r.api.failPosts = false;
      await tester.tap(find.text(ChatStrings.retry));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }

      expect(find.text('Temporary outage'), findsNothing);
      expect(r.conv.pendingMessages, isEmpty);
      expect(r.conv.messages.any((m) => m.text == 'try again'), isTrue);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('burst confirmation of earlier loc-1 does not overwrite UndoPill for newer loc-2', (tester) async {
      final r = await _readyChat(messages: [_msg(1, text: 'hi')]);
      final gate1 = Completer<void>();
      final gate2 = Completer<void>();
      r.api.postGates.addAll([gate1, gate2]);

      await pumpAt(tester, phone, ChatScreen(app: r.app, conversationId: r.convId));
      await tester.pump(const Duration(seconds: 2));

      // Send burst 1 (loc-1) then burst 2 (loc-2) while both are in flight.
      await tester.enterText(find.byType(TextField), 'burst first');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'burst second');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await tester.pump();

      expect(r.conv.pendingMessages, hasLength(2));
      expect(find.byType(UndoPill), findsOneWidget);

      // Complete only burst 1 (loc-1): UndoPill must stay aimed at loc-2, not loc-1!
      gate1.complete();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(r.conv.messages.any((m) => m.text == 'burst first' && !m.retracted), isTrue);
      expect(r.conv.pendingMessages, hasLength(1));
      expect(r.conv.pendingMessages.single.text, 'burst second');

      // Tapping Undo now must cancel burst 2 (loc-2) and leave burst 1 intact.
      final secondPending = r.conv.pendingMessages.single;
      await tester.tap(find.text(ChatStrings.undo));
      await tester.pump();
      expect(find.byType(UndoPill), findsNothing);
      expect(r.conv.pendingMessages, isEmpty);
      expect(secondPending.cancelRequested, isTrue);

      gate2.complete();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(r.conv.pendingMessages, isEmpty);
      final first = r.conv.messages.firstWhere((m) => m.text == 'burst first');
      expect(first.retracted, isFalse);
      final second = r.conv.messages.firstWhere((m) => m.seq != first.seq && m.seq > 1);
      expect(second.retracted, isTrue);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('FailedRow shows error reason with fallback and Dismiss discards failed pending message', (tester) async {
      // Fallback to ChatStrings.notSent when error is omitted.
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: FailedRow(
            text: 'fallback msg',
            onRetry: () {},
          ),
        ),
      );
      expect(find.text(ChatStrings.notSent), findsOneWidget);
      expect(find.byTooltip('Dismiss'), findsNothing);

      // Live ChatScreen: failed optimistic send shows error reason and Dismiss removes it.
      final r = await _readyChat(messages: [_msg(1, text: 'hi')]);
      r.api.failPosts = true;

      await pumpAt(tester, phone, ChatScreen(app: r.app, conversationId: r.convId));
      await tester.pump(const Duration(seconds: 2));

      await tester.enterText(find.byType(TextField), 'discard me');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }

      expect(find.text('Temporary outage'), findsOneWidget);
      expect(find.byTooltip('Dismiss'), findsOneWidget);
      expect(r.conv.pendingMessages, hasLength(1));

      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pump();

      expect(find.text('Temporary outage'), findsNothing);
      expect(find.text('discard me'), findsNothing);
      expect(r.conv.pendingMessages, isEmpty);
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('Keyboard stability & Android keyboard GIF insertion', () {
    testWidgets('tapping chat messages keeps composer focus; back button unfocuses', (tester) async {
      final r = await _readyChat(messages: [_msg(1, text: 'tap me')]);
      await pumpAt(
        tester,
        phone,
        Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => ChatScreen(app: r.app, conversationId: r.convId),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 2));

      await tester.tap(find.byType(TextField));
      await tester.pump();
      final tf = tester.widget<TextField>(find.byType(TextField));
      expect(tf.focusNode!.hasFocus, isTrue);

      // Tapping outside on a message does not dismiss the keyboard.
      await tester.tap(find.text('tap me'));
      await tester.pump();
      expect(tf.focusNode!.hasFocus, isTrue);

      // Back button explicitly unfocuses.
      await tester.tap(find.byTooltip(ChatStrings.back));
      await tester.pump();
      expect(tf.focusNode!.hasFocus, isFalse);
    });

    testWidgets('contentInsertionConfiguration stages GIF with sanitized filename', (tester) async {
      final r = await _readyChat(messages: const []);
      final controller = TextEditingController();
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ChatComposer(
              app: r.app,
              conversation: r.conv,
              controller: controller,
              focus: focus,
              enabled: true,
              hint: 'Message bob',
              replyTo: null,
              editing: null,
              onCancelReply: () {},
              onCancelEdit: () {},
              onChanged: (_) {},
              onFailed: (_, _) {},
              onSentUndoable: (_) {},
            ),
          ),
        ),
      );

      final tf = tester.widget<TextField>(find.byType(TextField));
      final cfg = tf.contentInsertionConfiguration;
      expect(cfg, isNotNull);
      expect(
        cfg!.allowedMimeTypes,
        containsAll(['image/gif', 'image/png', 'image/jpeg', 'image/webp']),
      );

      // 1. Named Android content:// URI keeps only clean basename.
      await tester.runAsync(() async {
        cfg.onContentInserted(
          KeyboardInsertedContent.fromJson({
            'uri': 'content://com.google.android.inputmethod.latin.fileprovider/content/giphy_cat.gif',
            'mimeType': 'image/gif',
            'data': _gifBytes,
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.byType(AttachmentChip), findsOneWidget);
      expect(find.text('giphy_cat.gif'), findsOneWidget);
      expect(find.textContaining('content://'), findsNothing);

      // 2. Opaque content:// URI without image extension falls back to safe MIME name.
      await tester.runAsync(() async {
        cfg.onContentInserted(
          KeyboardInsertedContent.fromJson({
            'uri': 'content://com.samsung.keyboard/media/98765',
            'mimeType': 'image/gif',
            'data': _gifBytes,
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.byType(AttachmentChip), findsNWidgets(2));
      expect(find.text('image.gif'), findsOneWidget);
    });
  });

  group('V5 visual craft, header, pins, multi-tab & message list', () {
    testWidgets('ChatHeader shows indicator instead of duplicating draft and uses 36dp avatar', (tester) async {
      final r = await _readyChat(messages: [_msg(1)]);
      r.conv.typers['bob'] = LiveDraft(
        sender: 'bob',
        text: 'secret full draft text',
        indicator: false,
        seq: 1,
      );
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: ChatHeader(app: r.app, conversation: r.conv, embedded: false),
        ),
      );
      expect(find.text(ChatStrings.typingNow), findsOneWidget);
      expect(find.text('secret full draft text'), findsNothing);
      final avatar = tester.widget<YapAvatar>(find.byType(YapAvatar));
      expect(avatar.size, 36);

      // Group header shows "bob is typing…" instead of raw draft.
      final g = await _readyChat(group: true, messages: [_msg(1)]);
      g.conv.typers['bob'] = LiveDraft(
        sender: 'bob',
        text: 'group draft',
        indicator: false,
        seq: 1,
      );
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: ChatHeader(app: g.app, conversation: g.conv, embedded: false),
        ),
      );
      expect(find.text(GroupStrings.indicatorTyping('bob')), findsOneWidget);
      expect(find.text('group draft'), findsNothing);
    });

    testWidgets('PinnedMessagesBar uses no IntrinsicHeight and sheet clamps with keyboard', (tester) async {
      final r = await _readyChat(
        messages: [
          _msg(1, text: 'first pin', sender: 'bob'),
          _msg(2, text: 'second pin', sender: 'bob'),
        ],
      );
      r.conv.recordPin(1, controlSeq: 10, on: true);
      r.conv.recordPin(2, controlSeq: 11, on: true);

      await pumpAt(
        tester,
        phone,
        MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 640),
            viewInsets: EdgeInsets.only(bottom: 300),
          ),
          child: Scaffold(
            body: Column(
              children: [
                PinnedMessagesBar(
                  app: r.app,
                  conversation: r.conv,
                  messages: r.app.pinnedMessages(r.convId),
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(
        find.descendant(
          of: find.byType(PinnedMessagesBar),
          matching: find.byType(IntrinsicHeight),
        ),
        findsNothing,
      );

      // Open sheet with 300px keyboard inset -> zero overflow!
      await tester.tap(find.text(PinStrings.count(2)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(PinStrings.pinnedMessages), findsOneWidget);
    });

    testWidgets('tapping Undo while optimistic send is in flight cancels it', (tester) async {
      final r = await _readyChat(messages: [_msg(1, text: 'hi')]);
      r.api.postGate = Completer<void>();

      await pumpAt(tester, phone, ChatScreen(app: r.app, conversationId: r.convId));
      await tester.pump(const Duration(seconds: 2));

      await tester.enterText(find.byType(TextField), 'cancel me');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await tester.pump();

      expect(find.byType(UndoPill), findsOneWidget);
      expect(r.conv.pendingMessages, hasLength(1));
      final pending = r.conv.pendingMessages.single;

      await tester.tap(find.text(ChatStrings.undo));
      await tester.pump();
      expect(find.byType(UndoPill), findsNothing);
      expect(r.conv.pendingMessages, isEmpty);
      expect(pending.cancelRequested, isTrue);

      r.api.postGate!.complete();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(r.conv.pendingMessages, isEmpty);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('Reply and Edit bars render cleanly with icons and no BoxDecoration assertion', (tester) async {
      final r = await _readyChat(messages: [_msg(1, text: 'original')]);
      final controller = TextEditingController();
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);

      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: Column(
            children: [
              ChatComposer(
                app: r.app,
                conversation: r.conv,
                controller: controller,
                focus: focus,
                enabled: true,
                hint: 'Message bob',
                replyTo: _msg(1, text: 'original'),
                editing: null,
                onCancelReply: () {},
                onCancelEdit: () {},
                onChanged: (_) {},
                onFailed: (_, _) {},
                onSentUndoable: (_) {},
              ),
              ChatComposer(
                app: r.app,
                conversation: r.conv,
                controller: controller,
                focus: focus,
                enabled: true,
                hint: 'Message bob',
                replyTo: null,
                editing: _msg(2, mine: true, text: 'typo'),
                onCancelReply: () {},
                onCancelEdit: () {},
                onChanged: (_) {},
                onFailed: (_, _) {},
                onSentUndoable: (_) {},
              ),
            ],
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.reply_rounded), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
    });

    testWidgets('multi-tab conflict shows calm banner and Use here calls takeOverSession', (tester) async {
      final tabLock = _ConflictTabLock();
      final app = YapApp(
        core: _core,
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:9',
        tabLock: tabLock,
      );
      final key = await app.store.secretKey('local.alice');
      await app.store.putString('last_user', 'alice');
      await app.store.putSecret('session.alice', 'tok');
      await app.store.putString('deviceid.alice', 'dev-1');
      await app.store.putBytes('device.alice', _core.deviceExport(_alice, key));
      await app.store.putSecret('hist.alice', base64Encode(Uint8List(32)));
      final c = Conversation(
        id: 'c-tab',
        peer: 'bob',
        state: ConversationState.joined,
        messages: [_msg(1, text: 'cached')],
      );
      await app.store.putBytes(
        'convs.alice',
        _core.vaultSeal(
          key,
          'convs:alice',
          Uint8List.fromList(utf8.encode(jsonEncode([c.metaJson()]))),
        ),
      );
      // Offline boot fails api.me with status 0 -> enters offline session -> acquires _ConflictTabLock -> multiTabConflict = true!
      app.api = _OfflineApi();
      await app.boot();
      expect(app.multiTabConflict, isTrue);
      app.debugAddConversation(c);

      await pumpAt(tester, phone, ChatScreen(app: app, conversationId: 'c-tab'));
      await tester.pump(const Duration(seconds: 2));

      expect(find.text('Yappitron is open in another tab.'), findsOneWidget);
      expect(find.text('Use here'), findsOneWidget);
      final composerField = tester.widget<TextField>(find.byType(TextField));
      expect(composerField.enabled, isFalse);

      await tester.tap(find.text('Use here'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tabLock.takeOverCalls, 1);
      expect(app.multiTabConflict, isFalse);
      expect(find.text('Yappitron is open in another tab.'), findsNothing);
      final reenabledField = tester.widget<TextField>(find.byType(TextField));
      expect(reenabledField.enabled, isTrue);
      await tester.pumpWidget(const SizedBox());
      app.dispose();
      await tester.pump(const Duration(seconds: 16));
    });

    testWidgets('ChatList shows multi-tab recovery banner and hides delivery ticks for pending messages', (tester) async {
      final tabLock = _ConflictTabLock();
      final app = YapApp(
        core: _core,
        store: MemoryStore(),
        serverUrl: 'http://127.0.0.1:9',
        tabLock: tabLock,
      );
      final key = await app.store.secretKey('local.alice');
      await app.store.putString('last_user', 'alice');
      await app.store.putSecret('session.alice', 'tok');
      await app.store.putString('deviceid.alice', 'dev-1');
      await app.store.putBytes('device.alice', _core.deviceExport(_alice, key));
      await app.store.putSecret('hist.alice', base64Encode(Uint8List(32)));
      app.api = _OfflineApi();
      await app.boot();
      expect(app.multiTabConflict, isTrue);

      final pendingConv = Conversation(
        id: 'c-pending',
        peer: 'bob',
        state: ConversationState.joined,
        messages: [
          _msg(
            -1,
            mine: true,
            text: 'still sending',
            localId: 'loc-pending',
            sendStatus: MessageSendStatus.sending,
          ),
        ],
      );
      app.debugAddConversation(pendingConv);

      await pumpAt(
        tester,
        phone,
        ChatList(app: app, selectedId: null, onOpen: (_) {}),
      );
      await tester.pump();

      // Multi-tab banner appears on ChatList even before opening a chat.
      expect(find.text('Yappitron is open in another tab.'), findsOneWidget);
      expect(find.text('Use here'), findsOneWidget);
      // Pending outgoing message must NOT render delivery ticks.
      expect(find.byType(ReceiptTicks), findsNothing);

      // Reclaiming session clears the banner in ChatList.
      await tester.tap(find.text('Use here'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tabLock.takeOverCalls, 1);
      expect(app.multiTabConflict, isFalse);
      expect(find.text('Yappitron is open in another tab.'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      app.dispose();
      await tester.pump(const Duration(seconds: 16));
    });

    testWidgets('ChatMessageList uses single RepaintBoundary per row and scrollToSeq finds localId message', (tester) async {
      final msgs = [
        _msg(1, text: 'target message', mine: true, localId: 'loc-target', at: _t0),
        for (var i = 2; i <= 55; i++)
          _msg(
            i,
            text: 'filler message $i ${'word ' * (i % 7 + 1)}',
            at: _t0.add(Duration(minutes: i * 4)),
          ),
      ];
      final r = await _readyChat(messages: msgs);
      final entries = buildTimeline(
        visible: msgs,
        isGroup: false,
        firstUnread: null,
        unread: 0,
        typers: const [],
        failed: const [],
        dayLabel: (_) => 'Dec 16',
      );
      final listKey = GlobalKey<ChatMessageListState>();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: ChatMessageList(
            key: listKey,
            app: r.app,
            conversation: r.conv,
            controller: scroll,
            entries: entries,
            topPadding: 0,
            highlightSeq: null,
            enterSeqs: const {},
            crossfadeSeqs: const {},
            replyTarget: (seq) => r.conv.messageAt(seq),
            onRetry: (_) {},
          ),
        ),
      );

      final listView = tester.widget<ListView>(find.byType(ListView));
      final delegate = listView.childrenDelegate as SliverChildBuilderDelegate;
      expect(delegate.addRepaintBoundaries, isFalse);

      // Jump from newest (seq 55) to oldest (seq 1, keyed by localId 'loc-target').
      listKey.currentState!.scrollToSeq(1);
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('target message'), findsOneWidget);
    });
  });
}

class _OfflineApi extends ApiClient {
  _OfflineApi() : super('http://127.0.0.1:9');

  @override
  Future<String> me({Duration? timeout, bool? retry}) =>
      Future.error(ApiException(0, 'Offline'));

  @override
  Future<Map<String, dynamic>> callsConfig() =>
      Future.error(ApiException(0, 'Offline'));

  @override
  Future<int> keyPackageCount() => Future.error(ApiException(0, 'Offline'));

  @override
  Future<List<PendingDeviceDto>> pendingDevices() =>
      Future.error(ApiException(0, 'Offline'));
}
