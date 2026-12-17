// Group chats without the Rust core: the conversation record (JSON round trip, old records
// still loading) and the group widgets. Run with: flutter test test/groups_test.dart

import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings.dart';
import 'package:yappitron/src/ui/groups/group_avatar.dart';
import 'package:yappitron/src/ui/groups/group_messages.dart';
import 'package:yappitron/src/ui/groups/group_text.dart';
import 'package:yappitron/src/ui/strings/groups.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/theme/widgets.dart';

Conversation groupConv() => Conversation(
      id: 'c1',
      peer: 'ana, bo',
      state: ConversationState.joined,
      kind: 'group',
      name: 'Trio',
      nameSeq: 4,
      creator: 'me',
      members: [
        GroupMember(username: 'me', state: 'joined'),
        GroupMember(username: 'ana', state: 'joined'),
        GroupMember(username: 'bo', state: 'invited'),
        GroupMember(username: 'cy', state: 'left'),
      ],
      timerSeconds: 60,
      timerSeq: 7,
      chat: ChatSettings(typingMode: TypingMode.indicator),
    )
      ..receipts['ana'] = (delivered: 9, read: 8)
      ..typers['bo'] = LiveDraft(sender: 'bo', text: 'hi', indicator: false, seq: 3);

Widget themed(Widget child) => MaterialApp(
      theme: yapTheme(Brightness.light),
      home: Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: child)),
    );

void main() {
  group('conversation record', () {
    test('kind, name, creator, members, timer, receipts and chat settings survive a JSON round trip', () {
      final c = groupConv();
      final back = Conversation.fromMeta(jsonDecode(jsonEncode(c.metaJson())) as Map<String, dynamic>);
      expect(back.kind, 'group');
      expect(back.isGroup, isTrue);
      expect(back.name, 'Trio');
      expect(back.nameSeq, 4);
      expect(back.title, 'Trio');
      expect(back.creator, 'me');
      expect([for (final m in back.members) (m.username, m.state)], [
        ('me', 'joined'),
        ('ana', 'joined'),
        ('bo', 'invited'),
        ('cy', 'left'),
      ]);
      expect(back.timerSeconds, 60);
      expect(back.timerSeq, 7);
      expect(back.receipts['ana']!.delivered, 9);
      expect(back.receipts['ana']!.read, 8);
      expect(back.chat.typingMode, TypingMode.indicator);
    });

    test('typing is live only: it is never stored', () {
      final c = groupConv();
      expect(c.typers, isNotEmpty);
      final back = Conversation.fromMeta(jsonDecode(jsonEncode(c.metaJson())) as Map<String, dynamic>);
      expect(back.typers, isEmpty);
      expect(jsonEncode(c.metaJson()), isNot(contains('typing is live')));
    });

    test('a group without a name is titled by the other people', () {
      final c = groupConv()..name = null;
      expect(c.title, 'ana, bo');
    });

    test('a direct chat stores no group fields and keeps its title', () {
      final c = Conversation(id: 'd', peer: 'ana', state: ConversationState.joined);
      final json = c.metaJson();
      expect(json.containsKey('kind'), isFalse);
      expect(json.containsKey('members'), isFalse);
      final back = Conversation.fromMeta(json);
      expect(back.kind, 'dm');
      expect(back.isGroup, isFalse);
      expect(back.title, 'ana');
    });

    test('conversations stored before groups existed still load as direct chats', () {
      final old = <String, dynamic>{
        'id': 'old',
        'peer': 'ana',
        'state': 'joined',
        'lastSeq': 12,
        'liveTyping': false,
        'unread': 2,
        'stale': false,
        'archiveUntil': 0,
        'archiveSeq': 0,
        'sent': [3, 5],
      };
      final c = Conversation.fromMeta(old);
      expect(c.kind, 'dm');
      expect(c.members, isEmpty);
      expect(c.creator, isNull);
      expect(c.name, isNull);
      expect(c.title, 'ana');
      expect(c.lastSeq, 12);
      expect(c.unread, 2);
      expect(c.chat.typingMode, TypingMode.indicator, reason: 'an old "live typing off" becomes indicator only');
      expect(c.sentSeqs, {3, 5});
    });

    test('a malformed member entry in a stored record is skipped, not fatal', () {
      final c = Conversation.fromMeta({
        'id': 'g',
        'peer': 'x',
        'state': 'joined',
        'lastSeq': 0,
        'kind': 'group',
        'members': [
          {'u': 'ana', 's': 'joined'},
          {'u': 42},
          'nope',
        ],
      });
      expect([for (final m in c.members) m.username], ['ana']);
    });
  });

  group('group text', () {
    test('typing summaries read naturally for one to many people', () {
      expect(typingSummary([]), isNull);
      expect(typingSummary(['ana']), 'ana is typing');
      expect(typingSummary(['ana', 'bo']), 'ana and bo are typing');
      expect(typingSummary(['ana', 'bo', 'cy']), 'ana, bo and cy are typing');
      expect(typingSummary(['ana', 'bo', 'cy', 'di']), 'ana, bo and 2 others are typing');
    });

    test('the last line shows who wrote it; system lines are shown as they are', () {
      final mine = ChatMessage(seq: 1, mine: true, time: DateTime(2026), text: 'hi', sender: 'me');
      final theirs = ChatMessage(seq: 2, mine: false, time: DateTime(2026), text: 'hey', sender: 'ana');
      final sys = ChatMessage(seq: 3, mine: false, time: DateTime(2026), text: 'ana added bo', sender: 'ana', ctl: 'sys');
      expect(lastLine(last: mine, senderName: 'me'), 'You: hi');
      expect(lastLine(last: theirs, senderName: 'ana'), 'ana: hey');
      expect(lastLine(last: sys, senderName: 'ana'), 'ana added bo');
      expect(lastLine(last: null, senderName: null), GroupStrings.noMessagesYet);
    });

    test('runs of messages from one person show the name once, and the avatar at the end', () {
      ChatMessage msg(int seq, String who, {bool mine = false, String? ctl}) =>
          ChatMessage(seq: seq, mine: mine, time: DateTime(2026), text: 'x', sender: who, ctl: ctl);
      final list = [
        msg(1, 'ana'),
        msg(2, 'ana'),
        msg(3, 'bo'),
        msg(4, 'me', mine: true),
        msg(5, 'ana', ctl: 'sys'),
        msg(6, 'ana'),
      ];
      expect((runEdges(list, 0).showName, runEdges(list, 0).showAvatar), (true, false));
      expect((runEdges(list, 1).showName, runEdges(list, 1).showAvatar), (false, true));
      expect((runEdges(list, 2).showName, runEdges(list, 2).showAvatar), (true, true));
      expect((runEdges(list, 3).showName, runEdges(list, 3).showAvatar), (false, false));
      expect((runEdges(list, 5).showName, runEdges(list, 5).showAvatar), (true, true));
    });
  });

  group('widgets', () {
    testWidgets('the avatar stack shows up to three initials', (tester) async {
      await tester.pumpWidget(themed(const GroupAvatar(names: ['ana', 'bo', 'cy', 'di'])));
      expect(find.text('A'), findsOneWidget);
      expect(find.text('B'), findsOneWidget);
      expect(find.text('C'), findsOneWidget);
      expect(find.text('D'), findsNothing);
    });

    testWidgets('a draft shows its text, and screen readers hear who is typing', (tester) async {
      final semantics = tester.ensureSemantics();
      final draft = LiveDraft(sender: 'ana', text: 'are you the', indicator: false, seq: 1);
      await tester.pumpWidget(themed(TypingRow(name: 'ana', draft: draft)));
      expect(find.textContaining('are you the'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('ana is typing: are you the')), findsWidgets);
      semantics.dispose();
    });

    testWidgets('an indicator says only that the person types', (tester) async {
      final draft = LiveDraft(sender: 'bo', text: '', indicator: true, seq: 1);
      await tester.pumpWidget(themed(TypingRow(name: 'bo', draft: draft, showName: true)));
      expect(find.text('bo is typing…'), findsOneWidget);
      expect(find.byType(TypingDots), findsOneWidget);
    });

    testWidgets('several typers stack, each under their own name', (tester) async {
      final drafts = {
        'ana': LiveDraft(sender: 'ana', text: 'one', indicator: false, seq: 1),
        'bo': LiveDraft(sender: 'bo', text: '', indicator: true, seq: 1),
      };
      await tester.pumpWidget(themed(Column(
        children: [
          for (final d in drafts.values) TypingRow(name: d.sender, draft: d, showName: true),
        ],
      )));
      expect(find.text('ana'), findsOneWidget);
      expect(find.text('bo is typing…'), findsOneWidget);
    });

    testWidgets('system lines are centred text', (tester) async {
      await tester.pumpWidget(themed(const SystemLine(text: 'ana created the group')));
      expect(find.text('ana created the group'), findsOneWidget);
    });

    testWidgets('the typing dots stay still when the platform asks for less motion', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: yapTheme(Brightness.light),
        home: const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: TypingDots(color: Color(0xFF000000))),
        ),
      ));
      // Nothing is scheduled: the tree settles at once.
      await tester.pumpAndSettle();
      expect(find.byType(TypingDots), findsOneWidget);
    });

    testWidgets('the avatar keeps its colour and initial for a name', (tester) async {
      await tester.pumpWidget(themed(const YapAvatar(name: 'Zed')));
      expect(find.text('Z'), findsOneWidget);
    });

    test('group strings are plain: no exclamation marks', () {
      final all = [
        GroupStrings.needTwoToNine,
        GroupStrings.groupBusy,
        GroupStrings.removedBanner,
        GroupStrings.leaveGroupBody,
        GroupStrings.shareTypingHelp,
        GroupStrings.inviteBanner('ana', 'Trio'),
        GroupStrings.sysRemoved('ana', 'bo'),
      ];
      for (final s in all) {
        expect(s, isNot(contains('!')));
      }
    });
  });

}
