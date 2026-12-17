// Receipts without a server: the watermark decision, the debounce, what the ticks and the group
// summary show, and that the watermarks survive a save. Run with:
//   flutter test test/receipts_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/receipt_policy.dart';
import 'package:yappitron/src/state/settings.dart';
import 'package:yappitron/src/ui/receipts/receipt_ticks.dart';
import 'package:yappitron/src/ui/receipts/seen_by.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

/// Plan with the defaults of a joined, non-stale chat with receipts on and the chat open.
ReceiptPlan? plan({
  int recv = 5,
  int sentD = 0,
  int sentR = 0,
  bool joined = true,
  bool stale = false,
  bool wantD = true,
  bool wantR = true,
}) => planReceipts(
  recvSeq: recv,
  sentDelivered: sentD,
  sentRead: sentR,
  joined: joined,
  stale: stale,
  wantDelivered: wantD,
  wantRead: wantR,
);

ChatMessage msg(
  int seq, {
  bool mine = false,
  String sender = 'bo',
  String? ctl,
}) => ChatMessage(
  seq: seq,
  mine: mine,
  time: DateTime(2026, 1, 1),
  text: ctl == null ? 'hi $seq' : '',
  sender: sender,
  ctl: ctl,
);

Conversation dm({
  Map<String, ({int delivered, int read})>? receipts,
  List<ChatMessage>? messages,
}) {
  final c = Conversation(
    id: 'c1',
    peer: 'bo',
    state: ConversationState.joined,
    messages: messages,
  );
  c.receipts.addAll(receipts ?? {});
  return c;
}

Conversation groupChat({
  required List<GroupMember> members,
  Map<String, ({int delivered, int read})>? receipts,
  List<ChatMessage>? messages,
}) {
  final c = Conversation(
    id: 'g1',
    peer: 'bo, cy, di',
    state: ConversationState.joined,
    kind: 'group',
    members: members,
    messages: messages,
  );
  c.receipts.addAll(receipts ?? {});
  return c;
}

Widget wrap(Widget child, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: yapTheme(brightness),
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  group('planReceipts (what to send)', () {
    test('nothing when there is nothing new', () {
      expect(plan(recv: 0), isNull);
      expect(plan(recv: 5, sentD: 5, sentR: 5), isNull);
    });

    test('a read watermark carries the delivered one too', () {
      final p = plan(recv: 7, sentD: 3, sentR: 3)!;
      expect(p.data, {'d': 7, 'r': 7});
    });

    test('delivered only when read receipts are off', () {
      final p = plan(recv: 7, wantR: false)!;
      expect(p.data, {'d': 7});
    });

    test('delivered only while the chat is not open', () {
      expect(plan(recv: 4, wantR: false)!.read, isNull);
    });

    test('nothing when both toggles are off', () {
      expect(plan(wantD: false, wantR: false), isNull);
    });

    test('read off and delivered on: delivered moves, read does not', () {
      expect(plan(recv: 2, sentD: 1, wantR: false)!.data, {'d': 2});
      expect(plan(recv: 2, sentD: 2, wantR: false), isNull);
    });

    test('a watermark is only sent when it advances', () {
      expect(plan(recv: 5, sentD: 5, sentR: 4)!.data, {'d': 5, 'r': 5});
      expect(plan(recv: 5, sentD: 5, sentR: 5), isNull);
    });

    test('never for a request nobody accepted, a stale chat, or without a joined state', () {
      expect(plan(joined: false), isNull);
      expect(plan(stale: true), isNull);
      expect(
        plan(joined: false, stale: true, wantD: true, wantR: true),
        isNull,
      );
    });
  });

  group('Debouncer', () {
    testWidgets(
      'coalesces a burst into one call, and a later burst gets its own',
      (tester) async {
        final d = Debouncer(const Duration(milliseconds: 1500));
        var calls = 0;
        void tick() => d.schedule('c1', () => calls++);

        tick();
        await tester.pump(const Duration(milliseconds: 400));
        tick();
        await tester.pump(const Duration(milliseconds: 400));
        tick();
        expect(calls, 0, reason: 'still waiting for the window');
        expect(d.isPending('c1'), isTrue);

        await tester.pump(const Duration(milliseconds: 1500));
        expect(calls, 1);
        expect(d.isPending('c1'), isFalse);

        tick();
        await tester.pump(const Duration(milliseconds: 1500));
        expect(calls, 2);
      },
    );

    testWidgets('keys are independent, and cancel drops what is waiting', (
      tester,
    ) async {
      final d = Debouncer(const Duration(milliseconds: 1500));
      final ran = <String>[];
      d.schedule('a', () => ran.add('a'));
      d.schedule('b', () => ran.add('b'));
      d.cancel();
      await tester.pump(const Duration(seconds: 2));
      expect(ran, isEmpty);
    });
  });

  group('what a 1:1 message shows', () {
    test('sent, delivered, read follow the watermarks', () {
      final m = msg(10, mine: true, sender: 'al');
      expect(receiptOf(dm(), m), MessageReceipt.sent);
      expect(
        receiptOf(dm(receipts: {'bo': (delivered: 9, read: 0)}), m),
        MessageReceipt.sent,
      );
      expect(
        receiptOf(dm(receipts: {'bo': (delivered: 10, read: 0)}), m),
        MessageReceipt.delivered,
      );
      expect(
        receiptOf(dm(receipts: {'bo': (delivered: 10, read: 10)}), m),
        MessageReceipt.read,
      );
      // A read mark also covers delivery.
      expect(
        receiptOf(dm(receipts: {'bo': (delivered: 0, read: 12)}), m),
        MessageReceipt.read,
      );
    });
  });

  group('group summary', () {
    final members = [
      GroupMember(username: 'al', state: 'joined'),
      GroupMember(username: 'bo', state: 'joined'),
      GroupMember(username: 'cy', state: 'joined'),
      GroupMember(username: 'di', state: 'invited'),
      GroupMember(username: 'ed', state: 'left'),
    ];

    test('splits the active others into read, delivered and pending', () {
      final c = groupChat(
        members: members,
        receipts: {
          'bo': (delivered: 10, read: 10),
          'cy': (delivered: 10, read: 0),
        },
      );
      final r = groupReceiptsFor(c, msg(10, mine: true, sender: 'al'));
      expect(r.read, ['bo']);
      expect(r.delivered, ['cy']);
      expect(r.pending, [
        'di',
      ], reason: 'invited counts as active; left does not');
      expect(r.total, 3);
    });

    test('only the latest of my ordinary messages gets the summary', () {
      final mine9 = msg(9, mine: true, sender: 'al');
      final mine10 = msg(10, mine: true, sender: 'al');
      final c = groupChat(members: members, messages: [mine9, msg(11), mine10]);
      expect(isLatestOwnMessage(c, mine10), isTrue);
      expect(isLatestOwnMessage(c, mine9), isFalse);
      final rcpt = msg(12, mine: true, sender: 'al', ctl: 'rcpt');
      expect(
        isLatestOwnMessage(c, rcpt),
        isFalse,
        reason: 'control messages never get one',
      );
    });
  });

  group('persistence', () {
    test('watermarks round-trip through the saved conversation meta', () {
      final c = dm();
      c.recvSeq = 12;
      c.sentDelivered = 11;
      c.sentRead = 10;
      c.receipts['bo'] = (delivered: 9, read: 8);
      final back = Conversation.fromMeta(c.metaJson());
      expect(back.recvSeq, 12);
      expect(back.sentDelivered, 11);
      expect(back.sentRead, 10);
      expect(back.receipts['bo'], (delivered: 9, read: 8));
    });

    test(
      'an older saved conversation (no watermark keys) loads with zeros',
      () {
        final back = Conversation.fromMeta({
          'id': 'c1',
          'peer': 'bo',
          'state': 'joined',
          'lastSeq': 3,
          'liveTyping': true,
          'unread': 0,
          'stale': false,
          'archiveUntil': 0,
          'archiveSeq': 0,
          'sent': <int>[],
        });
        expect(back.recvSeq, 0);
        expect(back.sentDelivered, 0);
        expect(back.sentRead, 0);
        expect(
          back.metaJson().containsKey('recv'),
          isFalse,
          reason: 'zeros are not written',
        );
      },
    );

    test('per-chat overrides beat the global switches', () {
      final s = AppSettings(sendRead: false);
      final chat = ChatSettings(sendRead: true);
      expect(s.readFor(ChatSettings()), isFalse);
      expect(s.readFor(chat), isTrue);
      expect(s.deliveredFor(ChatSettings(sendDelivered: false)), isFalse);
      expect(s.deliveredFor(ChatSettings()), isTrue);
    });
  });

  group('widgets', () {
    testWidgets('ticks say sent, delivered, read to a screen reader', (
      tester,
    ) async {
      final m = msg(10, mine: true, sender: 'al');
      Future<void> pumpWith(
        Conversation c, {
        Brightness brightness = Brightness.light,
      }) => tester.pumpWidget(
        wrap(
          ReceiptTicks(conversation: c, message: m),
          brightness: brightness,
        ),
      );

      await pumpWith(dm());
      expect(find.bySemanticsLabel('Sent'), findsOneWidget);

      await pumpWith(dm(receipts: {'bo': (delivered: 10, read: 0)}));
      expect(find.bySemanticsLabel('Delivered'), findsOneWidget);
      expect(find.byIcon(Icons.done_all), findsOneWidget);

      await pumpWith(
        dm(receipts: {'bo': (delivered: 10, read: 10)}),
        brightness: Brightness.dark,
      );
      expect(find.bySemanticsLabel('Read'), findsOneWidget);
    });

    testWidgets(
      'no ticks for messages from others, control messages or groups',
      (tester) async {
        Future<void> pumpWith(Widget w) => tester.pumpWidget(wrap(w));

        await pumpWith(ReceiptTicks(conversation: dm(), message: msg(10)));
        expect(find.byIcon(Icons.done), findsNothing);
        expect(find.byIcon(Icons.done_all), findsNothing);

        await pumpWith(
          ReceiptTicks(
            conversation: dm(),
            message: msg(10, mine: true, sender: 'al', ctl: 'rcpt'),
          ),
        );
        expect(find.byIcon(Icons.done), findsNothing);

        final members = [
          GroupMember(username: 'al', state: 'joined'),
          GroupMember(username: 'bo', state: 'joined'),
        ];
        await pumpWith(
          ReceiptTicks(
            conversation: groupChat(members: members),
            message: msg(10, mine: true, sender: 'al'),
          ),
        );
        expect(find.byIcon(Icons.done), findsNothing);
      },
    );

    testWidgets('the group summary counts readers and opens the list', (
      tester,
    ) async {
      final members = [
        GroupMember(username: 'al', state: 'joined'),
        GroupMember(username: 'bo', state: 'joined'),
        GroupMember(username: 'cy', state: 'joined'),
      ];
      final mine = msg(10, mine: true, sender: 'al');
      final c = groupChat(
        members: members,
        messages: [mine],
        receipts: {
          'bo': (delivered: 10, read: 10),
          'cy': (delivered: 10, read: 0),
        },
      );
      await tester.pumpWidget(
        wrap(SeenBySummary(conversation: c, message: mine)),
      );
      expect(find.text('Seen by 1 of 2'), findsOneWidget);

      await tester.tap(find.text('Seen by 1 of 2'));
      await tester.pumpAndSettle();
      expect(find.text('Message status'), findsOneWidget);
      expect(find.text('Read'), findsOneWidget);
      expect(find.text('Delivered'), findsOneWidget);
      expect(find.text('bo'), findsOneWidget);
      expect(find.text('cy'), findsOneWidget);
    });

    testWidgets('before anyone reads, the summary says delivered', (
      tester,
    ) async {
      final members = [
        GroupMember(username: 'al', state: 'joined'),
        GroupMember(username: 'bo', state: 'joined'),
        GroupMember(username: 'cy', state: 'joined'),
      ];
      final mine = msg(10, mine: true, sender: 'al');
      final c = groupChat(
        members: members,
        messages: [mine],
        receipts: {'bo': (delivered: 10, read: 0)},
      );
      await tester.pumpWidget(
        wrap(SeenBySummary(conversation: c, message: mine)),
      );
      expect(find.text('Delivered to 1 of 2'), findsOneWidget);
    });
  });
}
