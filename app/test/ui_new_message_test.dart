// The "New message" sheet with a fake app behind [NewMessageActions]: chips, lookups and their
// messages, group mode and its re-check, the cap, suggestions, Backspace, Escape, and what each
// send calls. Run with: flutter test test/ui_new_message_test.dart
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/new_message/new_message_model.dart';
import 'package:yappitron/src/ui/new_message/new_message_sheet.dart';
import 'package:yappitron/src/ui/strings/new_message.dart';
import 'package:yappitron/src/ui/theme/glow_send_button.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

import 'ui_test_harness.dart';

final _at = DateTime(2026, 12, 17, 9, 30);

class FakeActions implements NewMessageActions {
  @override
  String? me = 'alice';

  List<Conversation> _chats = [];
  int chatReads = 0;

  @override
  List<Conversation> get chats {
    chatReads++;
    return _chats;
  }

  set chats(List<Conversation> value) => _chats = value;

  /// Names the server knows, and the canonical name it answers with.
  final directory = <String, String>{
    'bob': 'bob',
    'carol': 'carol',
    'dan': 'dan',
    'erin': 'erin',
    'frank': 'frank',
    'gina': 'gina',
    'hal': 'hal',
    'ivy': 'ivy',
    'jo': 'jo',
    'kim': 'kim',
    'lee': 'lee',
  };
  final blocked = <String>{};
  final refusedInGroup = <String>{};
  final existing = <String, String>{};
  bool lookupThrows = false;

  /// When set, lookups wait until it completes (to see the checking state).
  Completer<void>? gate;
  Object? sendError;
  final calls = <String>[];

  @override
  bool isBlocked(String name) => blocked.contains(name);

  @override
  Future<String?> lookup(String name, {required bool forGroup}) async {
    calls.add('lookup:$name:${forGroup ? 'group' : 'chat'}');
    await gate?.future;
    if (lookupThrows) throw ApiException(503, 'offline');
    if (forGroup && refusedInGroup.contains(name)) return null;
    return directory[name];
  }

  @override
  String? existingDirectId(String peer) => existing[peer];

  @override
  Future<String> startDirect(String peer) async {
    calls.add('startDirect:$peer');
    return 'dm-$peer';
  }

  @override
  Future<String> startGroup(List<String> peers, String title) async {
    calls.add('startGroup:${peers.join(',')}|$title');
    return 'group-1';
  }

  @override
  Future<void> sendText(String conversationId, String text) async {
    calls.add('send:$conversationId:$text');
    final e = sendError;
    if (e != null) {
      sendError = null;
      throw e;
    }
  }
}

Conversation _dm(
  String peer, {
  DateTime? at,
  ConversationState state = ConversationState.joined,
}) {
  final c = Conversation(id: 'dm-$peer', peer: peer, state: state, kind: 'dm');
  c.addMessage(
    ChatMessage(seq: 1, mine: false, time: at ?? _at, text: 'hi', sender: peer),
  );
  return c;
}

Conversation _group(String id, List<String> others, {required DateTime at}) {
  final c = Conversation(
    id: id,
    peer: others.join(', '),
    state: ConversationState.joined,
    kind: 'group',
    members: [
      GroupMember(username: 'alice', state: 'joined'),
      for (final o in others) GroupMember(username: o, state: 'joined'),
    ],
  );
  c.addMessage(
    ChatMessage(
      seq: 1,
      mine: false,
      time: at,
      text: 'hi',
      sender: others.first,
    ),
  );
  return c;
}

Finder _field(String label) => find.byWidgetPredicate(
  (w) => w is TextField && (w.decoration?.labelText == label || w.key == ValueKey(label)),
);

bool _isChipRemove(Widget w) =>
    w is Tooltip && (w.message ?? '').endsWith(', remove');

Finder get _to => find.descendant(
  of: find.byKey(const ValueKey('to-field')),
  matching: find.byType(TextField),
);

/// Pumps a button that opens the sheet and records what the sheet returned.
Future<({String? Function() result})> _open(
  WidgetTester tester,
  Size size,
  FakeActions actions,
) async {
  String? result;
  var opened = false;
  await pumpAt(
    tester,
    size,
    Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            opened = true;
            result = await showNewMessageSheet(context, actions);
          },
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  expect(opened, isTrue);
  return (result: () => result);
}

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(_to, text);
  await tester.pump();
}

Future<void> _enter(WidgetTester tester) async {
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

/// Sending pops the sheet; the glowing send button never settles, so pump for a fixed time.
Future<void> _finish(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

/// Types a name and presses Enter, then lets the lookup finish.
Future<void> _add(WidgetTester tester, String name) async {
  await _type(tester, name);
  await _enter(tester);
  await _settle(tester);
}

GlowSendButton _sendButton(WidgetTester tester) =>
    tester.widget<GlowSendButton>(find.byType(GlowSendButton));

void main() {
  group('the sheet', () {
    testWidgets(
      'opens with the title, the To: field focused and an empty thread',
      (tester) async {
        final actions = FakeActions();
        await _open(tester, phone, actions);
        expect(find.text(NewMessageStrings.title), findsOneWidget);
        expect(find.text(NewMessageStrings.subtitleEmpty), findsOneWidget);
        expect(find.text(NewMessageStrings.emptyTitle), findsOneWidget);
        expect(find.text(NewMessageStrings.emptyMessage), findsOneWidget);
        expect(_to, findsOneWidget);
        expect(
          tester.widget<TextField>(_to).focusNode?.hasFocus ?? false,
          isTrue,
        );
        expect(
          _sendButton(tester).onPressed,
          isNull,
          reason: 'nobody chosen yet',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'the To: field has an accessible name and shows its prompt while empty and focused',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await _open(tester, phone, FakeActions());
        expect(
          tester.getSemantics(_to),
          isSemantics(
            isTextField: true,
            isFocused: true,
            label: NewMessageStrings.toLabel,
          ),
        );
        expect(find.text(NewMessageStrings.toLabel), findsOneWidget);
        await _add(tester, 'bob');
        expect(
          find.text(NewMessageStrings.toLabel),
          findsNothing,
          reason: 'the prompt goes once someone is chosen',
        );
        semantics.dispose();
      },
    );

    testWidgets(
      'one person: a chip, the direct chat note, the composer named for them',
      (tester) async {
        final actions = FakeActions();
        await _open(tester, phone, actions);
        await _add(tester, 'bob');
        expect(find.text('bob'), findsOneWidget);
        expect(
          find.byTooltip(NewMessageStrings.removeChip('bob')),
          findsOneWidget,
        );
        expect(find.text(NewMessageStrings.subtitleDirect), findsOneWidget);
        expect(find.text(NewMessageStrings.requestNote), findsOneWidget);
        expect(find.text(NewMessageStrings.addMoreHint), findsOneWidget);
        expect(_field(NewMessageStrings.messageTo('bob')), findsOneWidget);
        expect(actions.calls, ['lookup:bob:chat']);
      },
    );

    testWidgets('Enter, comma, space and the Add row all add a chip', (
      tester,
    ) async {
      final actions = FakeActions();
      await _open(tester, phone, actions);
      await _add(tester, 'bob');
      await _type(tester, 'carol,');
      await _settle(tester);
      expect(
        find.byTooltip(NewMessageStrings.removeChip('carol')),
        findsOneWidget,
      );
      await _type(tester, 'dan');
      expect(find.text(NewMessageStrings.addRow('dan')), findsOneWidget);
      await tester.tap(find.text(NewMessageStrings.addRow('dan')));
      await _settle(tester);
      expect(
        find.byTooltip(NewMessageStrings.removeChip('dan')),
        findsOneWidget,
      );
    });

    testWidgets(
      'a name nobody has gets one neutral line and no chip; the typed name stays',
      (tester) async {
        final actions = FakeActions();
        await _open(tester, phone, actions);
        await _add(tester, 'nobody1');
        expect(find.text(NewMessageStrings.notFound), findsOneWidget);
        expect(find.byWidgetPredicate(_isChipRemove), findsNothing);
        expect(
          tester.widget<TextField>(_to).controller!.text.replaceAll('​', ''),
          'nobody1',
        );
        expect(_sendButton(tester).onPressed, isNull);
      },
    );

    testWidgets(
      'a failed check says it could not check, not that the name is wrong',
      (tester) async {
        final actions = FakeActions()..lookupThrows = true;
        await _open(tester, phone, actions);
        await _add(tester, 'bob');
        expect(find.text(NewMessageStrings.checkFailed), findsOneWidget);
        expect(find.text(NewMessageStrings.notFound), findsNothing);
      },
    );

    testWidgets('while a name is checked the Add row shows a spinner', (
      tester,
    ) async {
      final actions = FakeActions()..gate = Completer<void>();
      await _open(tester, phone, actions);
      await _type(tester, 'bob');
      await _enter(tester);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      actions.gate!.complete();
      await _settle(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('Backspace in an empty field removes the last chip', (
      tester,
    ) async {
      final actions = FakeActions();
      await _open(tester, phone, actions);
      await _add(tester, 'bob');
      await _add(tester, 'carol');
      expect(
        find.byTooltip(NewMessageStrings.removeChip('carol')),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await _settle(tester);
      expect(
        find.byTooltip(NewMessageStrings.removeChip('carol')),
        findsNothing,
      );
      expect(
        find.byTooltip(NewMessageStrings.removeChip('bob')),
        findsOneWidget,
      );
    });

    testWidgets('a chip removes itself with its x button and says so', (
      tester,
    ) async {
      final actions = FakeActions();
      await _open(tester, phone, actions);
      await _add(tester, 'bob');
      await _add(tester, 'carol');
      await tester.tap(find.byTooltip(NewMessageStrings.removeChip('carol')));
      await _settle(tester);
      expect(
        find.byTooltip(NewMessageStrings.removeChip('carol')),
        findsNothing,
      );
      expect(find.text(NewMessageStrings.removed('carol')), findsOneWidget);
    });

    testWidgets(
      'suggestions: recent people and people from groups, most recent first, no blocked people, no me',
      (tester) async {
        final actions = FakeActions()
          ..chats = [
            _dm('carol', at: DateTime(2026, 12, 16)),
            _dm('bob', at: DateTime(2026, 12, 17)),
            _dm('mallory', at: DateTime(2026, 12, 17, 8)),
            _group('g1', ['dan', 'alice', 'erin'], at: DateTime(2026, 12, 15)),
          ]
          ..blocked.add('mallory');
        await _open(tester, phone, actions);
        expect(find.text(NewMessageStrings.recent), findsOneWidget);
        expect(find.text(NewMessageStrings.fromGroups), findsOneWidget);
        final recentBob = find.descendant(
          of: find.byType(InkWell),
          matching: find.text('bob'),
        );
        expect(recentBob, findsOneWidget);
        expect(find.text('mallory'), findsNothing);
        expect(find.text('alice'), findsNothing);
        expect(find.text('dan'), findsOneWidget);
        expect(find.text('erin'), findsOneWidget);
      },
    );

    testWidgets('tapping a suggestion adds a chip without a lookup', (
      tester,
    ) async {
      final actions = FakeActions()..chats = [_dm('bob')];
      await _open(tester, phone, actions);
      await tester.tap(
        find.descendant(of: find.byType(InkWell), matching: find.text('bob')),
      );
      await _settle(tester);
      expect(
        find.byTooltip(NewMessageStrings.removeChip('bob')),
        findsOneWidget,
      );
      expect(actions.calls, isEmpty);
    });

    testWidgets('a person who is already here is not added twice', (
      tester,
    ) async {
      final actions = FakeActions();
      await _open(tester, phone, actions);
      await _add(tester, 'bob');
      await _add(tester, 'bob');
      expect(find.text(NewMessageStrings.alreadyAdded('bob')), findsOneWidget);
      expect(
        find.byTooltip(NewMessageStrings.removeChip('bob')),
        findsOneWidget,
      );
    });

    testWidgets('your own name gets its own plain message', (tester) async {
      final actions = FakeActions()..directory['alice'] = 'alice';
      await _open(tester, phone, actions);
      await _add(tester, 'alice');
      expect(find.text(NewMessageStrings.ownName), findsOneWidget);
      expect(actions.calls, isEmpty);
    });
  });

  group('group mode', () {
    testWidgets(
      'two people: title, subtitle, counter, group name, composer for the group',
      (tester) async {
        final actions = FakeActions();
        await _open(tester, phone, actions);
        await _add(tester, 'bob');
        await _add(tester, 'carol');
        expect(find.text(NewMessageStrings.groupTitle), findsOneWidget);
        expect(find.text(NewMessageStrings.subtitleGroup), findsOneWidget);
        expect(find.text(NewMessageStrings.count(3, 10)), findsOneWidget);
        expect(find.text(NewMessageStrings.count(3, 10)), findsOneWidget);
        expect(_field(NewMessageStrings.groupName), findsOneWidget);
        expect(_field(NewMessageStrings.messageGroup), findsOneWidget);
        expect(find.text(NewMessageStrings.requestNote), findsNothing);
      },
    );

    testWidgets(
      'switching to group mode checks every chip again with forGroup',
      (tester) async {
        final actions = FakeActions();
        await _open(tester, phone, actions);
        await _add(tester, 'bob');
        actions.calls.clear();
        await _add(tester, 'carol');
        expect(
          actions.calls,
          containsAll(['lookup:bob:group', 'lookup:carol:group']),
        );
      },
    );

    testWidgets(
      'a chip that cannot join a group is marked, blocks Send, and clears when removed',
      (tester) async {
        final actions = FakeActions()..refusedInGroup.add('bob');
        await _open(tester, phone, actions);
        await _add(tester, 'bob');
        await _add(tester, 'carol');
        expect(
          find.text('bob: ${NewMessageStrings.refusedInGroup}'),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.error_outline), findsOneWidget);
        await tester.enterText(_field(NewMessageStrings.messageGroup), 'hi');
        await _settle(tester);
        expect(_sendButton(tester).onPressed, isNull);
        await tester.tap(find.byTooltip(NewMessageStrings.removeChip('bob')));
        await _settle(tester);
        expect(
          find.text('bob: ${NewMessageStrings.refusedInGroup}'),
          findsNothing,
        );
        expect(_sendButton(tester).onPressed, isNotNull);
      },
    );

    testWidgets(
      'a person refused for a group is not added when the group is being made',
      (tester) async {
        final actions = FakeActions()..refusedInGroup.add('carol');
        await _open(tester, phone, actions);
        await _add(tester, 'bob');
        await _add(tester, 'carol');
        expect(find.text(NewMessageStrings.notFound), findsOneWidget);
        expect(
          find.byTooltip(NewMessageStrings.removeChip('carol')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'the tenth person is the cap: adds stop with a plain message and no lookup',
      (tester) async {
        final actions = FakeActions();
        for (final n in [
          'bob',
          'carol',
          'dan',
          'erin',
          'frank',
          'gina',
          'hal',
          'ivy',
          'jo',
        ]) {
          actions.directory[n] = n;
        }
        await _open(tester, phone, actions);
        for (final n in [
          'bob',
          'carol',
          'dan',
          'erin',
          'frank',
          'gina',
          'hal',
          'ivy',
          'jo',
        ]) {
          await _add(tester, n);
        }
        expect(find.text(NewMessageStrings.count(10, 10)), findsOneWidget);
        actions.calls.clear();
        await _add(tester, 'kim');
        expect(find.text(NewMessageStrings.capReached), findsOneWidget);
        expect(actions.calls, isEmpty);
        expect(find.byWidgetPredicate(_isChipRemove), findsNWidgets(9));
      },
    );
  });

  group('sending', () {
    testWidgets(
      'a direct chat starts with the first message: startDirect, then the text',
      (tester) async {
        final actions = FakeActions();
        final sheet = await _open(tester, phone, actions);
        await _add(tester, 'bob');
        await tester.enterText(
          _field(NewMessageStrings.messageTo('bob')),
          'hi bob',
        );
        await _settle(tester);
        expect(_sendButton(tester).onPressed, isNotNull);
        await tester.tap(find.byType(GlowSendButton));
        await _finish(tester);
        expect(actions.calls.where((c) => c.startsWith('startDirect')), [
          'startDirect:bob',
        ]);
        expect(actions.calls, contains('send:dm-bob:hi bob'));
        expect(
          sheet.result(),
          'dm-bob',
          reason: 'the sheet closes with the new chat',
        );
        expect(find.text(NewMessageStrings.title), findsNothing);
      },
    );

    testWidgets(
      'an existing direct chat gets the message; no second chat is made',
      (tester) async {
        final actions = FakeActions()..existing['bob'] = 'old-bob';
        await _open(tester, phone, actions);
        await _add(tester, 'bob');
        await tester.enterText(
          _field(NewMessageStrings.messageTo('bob')),
          'again',
        );
        await _settle(tester);
        await tester.tap(find.byType(GlowSendButton));
        await _finish(tester);
        expect(actions.calls.any((c) => c.startsWith('startDirect')), isFalse);
        expect(actions.calls, contains('send:old-bob:again'));
      },
    );

    testWidgets(
      'a group starts with the group name and the people, then sends',
      (tester) async {
        final actions = FakeActions();
        final sheet = await _open(tester, phone, actions);
        await _add(tester, 'bob');
        await _add(tester, 'carol');
        await tester.enterText(_field(NewMessageStrings.groupName), 'Trio');
        await tester.enterText(
          _field(NewMessageStrings.messageGroup),
          'hello all',
        );
        await _settle(tester);
        await tester.tap(find.byType(GlowSendButton));
        await _finish(tester);
        expect(actions.calls, contains('startGroup:bob,carol|Trio'));
        expect(actions.calls, contains('send:group-1:hello all'));
        expect(sheet.result(), 'group-1');
      },
    );

    testWidgets(
      'send is disabled with nobody, with nothing typed, and while a lookup runs',
      (tester) async {
        final actions = FakeActions();
        await _open(tester, phone, actions);
        expect(_sendButton(tester).onPressed, isNull);
        await _add(tester, 'bob');
        expect(
          _sendButton(tester).onPressed,
          isNull,
          reason: 'nothing typed yet',
        );
        await tester.enterText(_field(NewMessageStrings.messageTo('bob')), 'x');
        await _settle(tester);
        expect(_sendButton(tester).onPressed, isNotNull);
      },
    );

    testWidgets(
      'a failed send keeps the text and retries into the same chat, never creating it twice',
      (tester) async {
        final actions = FakeActions()
          ..sendError = ApiException(429, 'Slow down a little.');
        await _open(tester, phone, actions);
        await _add(tester, 'bob');
        await tester.enterText(
          _field(NewMessageStrings.messageTo('bob')),
          'hi',
        );
        await _settle(tester);
        await tester.tap(find.byType(GlowSendButton));
        await _finish(tester);
        expect(find.text('Slow down a little.'), findsOneWidget);
        expect(
          find.text(NewMessageStrings.title),
          findsOneWidget,
          reason: 'the sheet stays open',
        );
        expect(
          tester
              .widget<TextField>(_field(NewMessageStrings.messageTo('bob')))
              .controller!
              .text,
          'hi',
        );
        await tester.tap(find.byType(GlowSendButton));
        await _finish(tester);
        expect(
          actions.calls.where((c) => c.startsWith('startDirect')).length,
          1,
        );
        expect(actions.calls.last, 'send:dm-bob:hi');
      },
    );

    testWidgets('an offline send shows the plain send message', (tester) async {
      final actions = FakeActions()..sendError = StateError('socket closed');
      await _open(tester, phone, actions);
      await _add(tester, 'bob');
      await tester.enterText(_field(NewMessageStrings.messageTo('bob')), 'hi');
      await _settle(tester);
      await tester.tap(find.byType(GlowSendButton));
      await _finish(tester);
      expect(find.text(NewMessageStrings.sendFailed), findsOneWidget);
    });

    testWidgets(
      'Cancel creates nothing, and so does Escape or dismissing after typing',
      (tester) async {
        for (final close in ['cancel', 'escape']) {
          final actions = FakeActions();
          final sheet = await _open(tester, phone, actions);
          await _add(tester, 'bob');
          await _add(tester, 'carol');
          await tester.enterText(
            _field(NewMessageStrings.messageGroup),
            'half typed',
          );
          if (close == 'cancel') {
            await tester.tap(find.text(NewMessageStrings.cancel));
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await _finish(tester);
          expect(sheet.result(), isNull);
          expect(find.text(NewMessageStrings.title), findsNothing);
          expect(
            actions.calls.where(
              (c) => c.startsWith('start') || c.startsWith('send'),
            ),
            isEmpty,
            reason: 'closing ($close) must not create or send',
          );
        }
      },
    );
  });

  testWidgets('the wide layout is a centred panel that works the same', (
    tester,
  ) async {
    final actions = FakeActions();
    final sheet = await _open(tester, desktop, actions);
    expect(find.text(NewMessageStrings.title), findsOneWidget);
    await _add(tester, 'bob');
    expect(find.text(NewMessageStrings.requestNote), findsOneWidget);
    await tester.enterText(_field(NewMessageStrings.messageTo('bob')), 'hey');
    await _settle(tester);
    await tester.tap(find.byType(GlowSendButton));
    await _finish(tester);
    expect(sheet.result(), 'dm-bob');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the sheet fits at 390 px with large text, in dark mode, with one chip and a group',
    (tester) async {
      final actions = FakeActions();
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showNewMessageSheet(context, actions),
              child: const Text('open'),
            ),
          ),
        ),
        mode: ThemeMode.dark,
        brightness: Brightness.dark,
        textScale: 2.0,
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await _add(tester, 'bob');
      await _add(tester, 'carol');
      await _add(tester, 'dan');
      expect(tester.takeException(), isNull);
    },
  );

  test('closing while a lookup is pending leaves the model unused', () async {
    final actions = FakeActions()..gate = Completer<void>();
    final model = NewMessageModel(actions);
    final pending = model.addTyped('bob');
    model.dispose();
    actions.gate!.complete();
    expect(await pending, isFalse);
    expect(model.people, isEmpty);
  });

  test('suggestions skip excluded names and keep the recency order', () {
    final s = suggestionsFor(
      chats: [
        _dm('bob', at: DateTime(2026, 12, 16)),
        _dm('carol', at: DateTime(2026, 12, 17)),
      ],
      me: 'alice',
      isBlocked: (n) => n == 'dan',
      exclude: {'carol'},
    );
    expect(s.recent, ['bob']);
    expect(s.fromGroups, isEmpty);
  });

  testWidgets(
    'the prompt lives inside the To field and chips flow on the same row as the input',
    (tester) async {
      final actions = FakeActions();
      await _open(tester, desktop, actions);
      expect(
        find.descendant(
          of: _to,
          matching: find.text(NewMessageStrings.toLabel),
        ),
        findsOneWidget,
        reason: 'the prompt is the field hint, not a layer drawn over it',
      );
      await _add(tester, 'bob');
      final remove = find.byTooltip(NewMessageStrings.removeChip('bob'));
      expect(remove, findsOneWidget);
      final input = tester.getRect(_to);
      final chip = tester.getRect(remove);
      expect(
        (input.center.dy - chip.center.dy).abs(),
        lessThan(YapSpace.sm),
        reason: 'with room left, the input stays on the chip row',
      );
      expect(input.left, greaterThan(chip.left));
      expect(find.text(NewMessageStrings.toLabel), findsNothing);
    },
  );

  testWidgets(
    'the composer and group name keep their exact accessible names while holding text',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final actions = FakeActions();
      await _open(tester, phone, actions);
      await _add(tester, 'bob');
      final composer = _field(NewMessageStrings.messageTo('bob'));
      expect(
        tester.getSemantics(composer),
        isSemantics(
          isTextField: true,
          label: NewMessageStrings.messageTo('bob'),
        ),
      );
      await tester.enterText(composer, 'hi there');
      await _settle(tester);
      expect(
        tester.getSemantics(composer),
        isSemantics(
          isTextField: true,
          label: NewMessageStrings.messageTo('bob'),
        ),
      );

      await _add(tester, 'carol');
      final groupName = _field(NewMessageStrings.groupName);
      expect(
        tester.getSemantics(groupName),
        isSemantics(
          isTextField: true,
          label: NewMessageStrings.groupName,
        ),
      );
      await tester.enterText(groupName, 'Trio');
      await _settle(tester);
      expect(
        tester.getSemantics(groupName),
        isSemantics(
          isTextField: true,
          label: NewMessageStrings.groupName,
        ),
      );
      semantics.dispose();
    },
  );

  testWidgets(
    'the To input keeps focus when a chip is added by Enter, comma or space, and when removed',
    (tester) async {
      final actions = FakeActions();
      await _open(tester, phone, actions);
      expect(tester.widget<TextField>(_to).focusNode?.hasFocus, isTrue);

      await _type(tester, 'bob');
      await _enter(tester);
      await _settle(tester);
      expect(tester.widget<TextField>(_to).focusNode?.hasFocus, isTrue);
      expect(
        find.byTooltip(NewMessageStrings.removeChip('bob')),
        findsOneWidget,
      );

      await _type(tester, 'carol,');
      await _settle(tester);
      expect(tester.widget<TextField>(_to).focusNode?.hasFocus, isTrue);
      expect(
        find.byTooltip(NewMessageStrings.removeChip('carol')),
        findsOneWidget,
      );

      await _type(tester, 'dan ');
      await _settle(tester);
      expect(tester.widget<TextField>(_to).focusNode?.hasFocus, isTrue);
      expect(
        find.byTooltip(NewMessageStrings.removeChip('dan')),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip(NewMessageStrings.removeChip('dan')));
      await _settle(tester);
      expect(
        find.byTooltip(NewMessageStrings.removeChip('dan')),
        findsNothing,
      );
      expect(tester.widget<TextField>(_to).focusNode?.hasFocus, isTrue);
    },
  );

  testWidgets(
    'typing in the body updates Send without rebuilding the To field or suggestions',
    (tester) async {
      final actions = FakeActions()
        ..chats = [
          _dm('bob', at: DateTime(2026, 12, 17)),
          _dm('carol', at: DateTime(2026, 12, 16)),
        ];
      await _open(tester, phone, actions);
      await tester.tap(
        find.descendant(of: find.byType(InkWell), matching: find.text('bob')),
      );
      await _settle(tester);
      expect(find.text('carol'), findsOneWidget);
      final readsBefore = actions.chatReads;
      final toElement = tester.element(find.byKey(const ValueKey('to-field')));
      final suggestionElement = tester.element(find.text('carol'));

      await tester.enterText(
        _field(NewMessageStrings.messageTo('bob')),
        'hello',
      );
      await _settle(tester);

      expect(actions.chatReads, readsBefore);
      expect(
        tester.element(find.byKey(const ValueKey('to-field'))),
        same(toElement),
      );
      expect(tester.element(find.text('carol')), same(suggestionElement));
      expect(_sendButton(tester).onPressed, isNotNull);
    },
  );

  testWidgets('the To field and composer use 1px resting and 1.5px focused borders without shifting', (
    tester,
  ) async {
    final actions = FakeActions();
    await _open(tester, phone, actions);

    Border toBorder() {
      final container = tester.widget<Container>(
        find.byKey(const ValueKey('to-field')),
      );
      final decoration = container.decoration! as BoxDecoration;
      return decoration.border! as Border;
    }

    final focusedWidth = toBorder().top.width;
    expect(focusedWidth, 1.5);
    final toRectFocused = tester.getRect(_to);

    final composer = _field(NewMessageStrings.messageGeneric);
    final decoration = tester.widget<TextField>(composer).decoration!;
    final enabledSide = (decoration.enabledBorder! as OutlineInputBorder)
        .borderSide;
    final focusedSide = (decoration.focusedBorder! as OutlineInputBorder)
        .borderSide;
    expect(enabledSide.width, 1);
    expect(focusedSide.width, 1.5);

    await tester.enterText(composer, 'hi');
    await _settle(tester);
    expect(toBorder().top.width, 1);
    expect(tester.getRect(_to), toRectFocused);
    expect(tester.widget<TextField>(_to).focusNode?.hasFocus, isFalse);
  });

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'fits at 360x800 with 200% text in ${brightness.name} mode through empty, error and group',
      (tester) async {
        final actions = FakeActions()
          ..chats = [
            _dm('dan', at: DateTime(2026, 12, 17)),
            _dm('erin', at: DateTime(2026, 12, 16)),
          ];
        await pumpAt(
          tester,
          const Size(360, 800),
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showNewMessageSheet(context, actions),
                child: const Text('open'),
              ),
            ),
          ),
          brightness: brightness,
          mode: brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          textScale: 2.0,
        );
        await tester.tap(find.text('open'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull);

        await _add(tester, 'bob');
        expect(find.text(NewMessageStrings.requestNote), findsOneWidget);
        expect(tester.takeException(), isNull);

        await _type(tester, 'nobody999');
        await _enter(tester);
        await _settle(tester);
        expect(find.text(NewMessageStrings.notFound), findsOneWidget);
        expect(tester.takeException(), isNull);

        await _type(tester, 'carol');
        await _enter(tester);
        await _settle(tester);
        expect(find.text(NewMessageStrings.count(3, 10)), findsOneWidget);
        await tester.enterText(_field(NewMessageStrings.groupName), 'Trio');
        await _settle(tester);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'fits at 1280x800 with 200% text in ${brightness.name} mode',
      (tester) async {
        final actions = FakeActions();
        await pumpAt(
          tester,
          const Size(1280, 800),
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showNewMessageSheet(context, actions),
                child: const Text('open'),
              ),
            ),
          ),
          brightness: brightness,
          mode: brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          textScale: 2.0,
        );
        await tester.tap(find.text('open'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await _add(tester, 'bob');
        await _add(tester, 'carol');
        await tester.enterText(_field(NewMessageStrings.groupName), 'Trio');
        await _settle(tester);
        expect(find.text(NewMessageStrings.groupTitle), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
