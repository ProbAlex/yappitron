// Native end-to-end test for group chats: real YapApp instances (the Rust core over FFI, real
// HTTP and WebSocket) against a real gateway. Run by e2e/run.sh; skipped when its environment
// variables are not set (see e2e_support.dart).

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings.dart';
import 'package:yappitron/src/ui/strings/groups.dart';

import 'e2e_support.dart';

Future<void> settle([int ms = 1200]) => Future<void>.delayed(Duration(milliseconds: ms));

Conversation convOf(YapApp app, String id) => app.conversation(id)!;

bool hasText(YapApp app, String id, String text) => app.conversation(id)?.messages.any((m) => m.text == text) ?? false;

Future<void> waitForText(YapApp app, String id, String text, String who) =>
    eventually(() => hasText(app, id, text), what: '$who to get "$text"');

void main() {
  final skip = e2eSkipReason;
  late YapCore core;

  setUpAll(() async {
    if (skip != null) return;
    core = await openCore();
  });

  test('a group of three: invitations, accepting, senders, typing from two people, typing modes, rename',
      () => diagnosing(() async {
        final (alice, _, aliceName) = await signUpApp(core, 'alice');
        final (bob, _, bobName) = await signUpApp(core, 'bob');
        final (carol, _, carolName) = await signUpApp(core, 'carol');

        final id = await alice.startGroup([bobName, carolName], 'Trio');
        expect(convOf(alice, id).kind, 'group');
        expect(convOf(alice, id).creator, aliceName);
        expect(convOf(alice, id).title, 'Trio');

        // Both get an invitation (a message request) with the group's details.
        await eventually(() => bob.conversation(id) != null, what: 'Bob to get the invitation');
        await eventually(() => carol.conversation(id) != null, what: 'Carol to get the invitation');
        for (final app in [bob, carol]) {
          // The name travels as its own message just after the invitation, so it may land a moment later.
          await eventually(() => convOf(app, id).title == 'Trio', what: 'the group name to arrive');
          expect(convOf(app, id).state, ConversationState.invited);
          expect(convOf(app, id).isGroup, isTrue);
          expect(convOf(app, id).creator, aliceName);
          expect(convOf(app, id).title, 'Trio');
          expect(convOf(app, id).peer, contains(aliceName));
        }
        await eventually(() => hasText(bob, id, GroupStrings.sysCreated(aliceName)), what: 'the created line');

        await bob.accept(convOf(bob, id));
        await carol.accept(convOf(carol, id));
        await eventually(() => convOf(alice, id).members.where((m) => m.username == bobName).single.state == 'joined',
            what: 'alice to see Bob join');
        await eventually(() => convOf(alice, id).members.where((m) => m.username == carolName).single.state == 'joined',
            what: 'alice to see Carol join');

        // Everyone's messages carry the right sender.
        await alice.send(convOf(alice, id), 'hi all');
        await waitForText(bob, id, 'hi all', 'bob');
        await waitForText(carol, id, 'hi all', 'carol');
        final fromAlice = convOf(bob, id).messages.singleWhere((m) => m.text == 'hi all');
        expect(fromAlice.sender, aliceName);
        expect(fromAlice.mine, isFalse);

        await bob.send(convOf(bob, id), 'hello from bob');
        await carol.send(convOf(carol, id), 'carol here');
        await waitForText(alice, id, 'hello from bob', 'alice');
        await waitForText(alice, id, 'carol here', 'alice');
        await waitForText(carol, id, 'hello from bob', 'carol');
        expect(convOf(alice, id).messages.singleWhere((m) => m.text == 'hello from bob').sender, bobName);
        expect(convOf(alice, id).messages.singleWhere((m) => m.text == 'carol here').sender, carolName);
        expect(convOf(carol, id).messages.singleWhere((m) => m.text == 'hello from bob').sender, bobName);
        expect(convOf(alice, id).messages.singleWhere((m) => m.text == 'carol here').mine, isFalse);

        // Two people type at once; the third sees both, each under their own name.
        alice.onDraftChanged(convOf(alice, id), 'alice is typing');
        bob.onDraftChanged(convOf(bob, id), 'bob is typing');
        await eventually(() => convOf(carol, id).typers[aliceName]?.text == 'alice is typing', what: 'alice seen typing');
        await eventually(() => convOf(carol, id).typers[bobName]?.text == 'bob is typing', what: 'bob seen typing');
        expect(convOf(carol, id).typingNames.toSet(), {aliceName, bobName});
        await eventually(() => convOf(alice, id).typers[bobName]?.text == 'bob is typing', what: 'alice sees bob typing');
        expect(convOf(alice, id).typers.containsKey(aliceName), isFalse, reason: 'nobody sees their own draft');

        // Sending clears that person's draft for everyone; the other draft stays.
        await alice.send(convOf(alice, id), 'alice is typing');
        await eventually(() => !convOf(carol, id).typers.containsKey(aliceName), what: 'alice draft to clear');
        expect(convOf(carol, id).typers[bobName]?.text, 'bob is typing');
        bob.clearDraft(convOf(bob, id));
        await eventually(() => !convOf(carol, id).typers.containsKey(bobName), what: 'bob draft to clear');

        // Typing modes. Bob switches to indicator only: Carol sees that he types, not what.
        await bob.setTypingMode(convOf(bob, id), TypingMode.indicator);
        alice.onDraftChanged(convOf(alice, id), 'full preview');
        await eventually(() => convOf(carol, id).typers[aliceName]?.text == 'full preview', what: 'alice preview to carol');
        await eventually(() => convOf(bob, id).typers[aliceName]?.text == 'full preview', what: 'alice preview to bob');
        bob.onDraftChanged(convOf(bob, id), 'secret words');
        await eventually(() => convOf(carol, id).typers[bobName]?.indicator == true, what: 'bob indicator to carol');
        expect(convOf(carol, id).typers[bobName]!.text, isEmpty, reason: 'the words are not sent');
        expect(convOf(alice, id).typers[bobName]!.indicator, isTrue);
        // What Bob himself sees is unchanged: Alice's full draft.
        expect(convOf(bob, id).typers[aliceName]!.indicator, isFalse);

        // Off sends nothing at all.
        bob.clearDraft(convOf(bob, id));
        await eventually(() => !convOf(carol, id).typers.containsKey(bobName), what: 'indicator to clear');
        await bob.setTypingMode(convOf(bob, id), TypingMode.off);
        bob.onDraftChanged(convOf(bob, id), 'typed while off');
        await settle();
        expect(convOf(carol, id).typers.containsKey(bobName), isFalse);
        expect(convOf(alice, id).typers.containsKey(bobName), isFalse);
        await bob.setTypingMode(convOf(bob, id), null);
        alice.clearDraft(convOf(alice, id));

        // Renaming shows everywhere.
        await alice.renameGroup(convOf(alice, id), 'Trio renamed');
        await eventually(() => convOf(bob, id).title == 'Trio renamed', what: 'the new name for bob');
        expect(convOf(carol, id).title, 'Trio renamed');
        await eventually(() => hasText(carol, id, GroupStrings.sysRenamed(aliceName, 'Trio renamed')), what: 'rename line');

        alice.dispose();
        bob.dispose();
        carol.dispose();
      }), skip: skip, timeout: const Timeout(Duration(seconds: 240)));

  test('people join and leave: a 4th member reads only new messages, a leaver is finished, a removed member is cut off',
      () => diagnosing(() async {
        final (alice, _, aliceName) = await signUpApp(core, 'alice');
        final (bob, _, bobName) = await signUpApp(core, 'bob');
        final (carol, _, carolName) = await signUpApp(core, 'carol');
        final (dave, _, daveName) = await signUpApp(core, 'dave');

        final id = await alice.startGroup([bobName, carolName], 'Crew');
        await eventually(() => bob.conversation(id) != null);
        await eventually(() => carol.conversation(id) != null);
        await bob.accept(convOf(bob, id));
        await carol.accept(convOf(carol, id));
        await alice.send(convOf(alice, id), 'before dave');
        await waitForText(carol, id, 'before dave', 'carol');

        // Dave is added: he is invited, and reads only what comes after he joins.
        await alice.addMember(convOf(alice, id), daveName);
        await eventually(() => dave.conversation(id) != null, what: 'dave invitation');
        await dave.accept(convOf(dave, id));
        await eventually(() => convOf(alice, id).members.where((m) => m.username == daveName).single.state == 'joined');
        await eventually(() => hasText(bob, id, GroupStrings.sysAdded(aliceName, daveName)), what: 'the added line');
        await alice.send(convOf(alice, id), 'hello dave');
        await waitForText(dave, id, 'hello dave', 'dave');
        expect(hasText(dave, id, 'before dave'), isFalse, reason: 'messages from before he joined stay unreadable to him');
        await dave.send(convOf(dave, id), 'hi, dave here');
        await waitForText(alice, id, 'hi, dave here', 'alice');
        expect(convOf(alice, id).messages.singleWhere((m) => m.text == 'hi, dave here').sender, daveName);

        // Bob leaves. He is gone at once; the others finish his removal (an MLS Remove commit).
        await bob.leaveGroup(convOf(bob, id));
        expect(bob.conversation(id), isNull);
        await eventually(() => convOf(alice, id).members.where((m) => m.username == bobName).single.state == 'removed',
            what: "Bob's removal to be committed by Alice");
        await eventually(() => convOf(carol, id).members.where((m) => m.username == bobName).single.state == 'removed',
            what: 'Carol to see the removal');
        // The server no longer hands Bob anything from the group.
        await expectLater(bob.api.messages(id, 0), throwsA(isA<ApiException>()));
        await carol.send(convOf(carol, id), 'bob is gone');
        await waitForText(alice, id, 'bob is gone', 'alice');
        await waitForText(dave, id, 'bob is gone', 'dave');
        expect(bob.conversation(id), isNull);

        // Alice removes Carol. She becomes read-only: she cannot read or send any more.
        await alice.removeMember(convOf(alice, id), carolName);
        expect(convOf(alice, id).members.where((m) => m.username == carolName).single.state, 'removed');
        await eventually(() => convOf(carol, id).stale, what: 'carol to be read-only');
        await alice.send(convOf(alice, id), 'carol is out');
        await waitForText(dave, id, 'carol is out', 'dave');
        await settle();
        expect(hasText(carol, id, 'carol is out'), isFalse, reason: 'a removed member cannot read later messages');
        await expectLater(carol.send(convOf(carol, id), 'still here?'), throwsA(isA<ApiException>()));
        expect(convOf(carol, id).title, 'Crew', reason: 'the history stays readable');

        // The rest carry on.
        await dave.send(convOf(dave, id), 'still here');
        await waitForText(alice, id, 'still here', 'alice');
        expect(convOf(alice, id).members.where((m) => m.state == 'joined').map((m) => m.username).toSet(), {aliceName, daveName});

        alice.dispose();
        bob.dispose();
        carol.dispose();
        dave.dispose();
      }), skip: skip, timeout: const Timeout(Duration(seconds: 300)));

  test('a declined invitation is cleaned up, and a second device of a member sees the group after approval',
      () => diagnosing(() async {
        final (alice, _, aliceName) = await signUpApp(core, 'alice');
        final (bob, _, bobName) = await signUpApp(core, 'bob');
        final (erin, _, erinName) = await signUpApp(core, 'erin');

        final id = await alice.startGroup([bobName, erinName], 'Club');
        await eventually(() => erin.conversation(id) != null, what: 'erin invitation');
        await eventually(() => bob.conversation(id) != null, what: 'bob invitation');
        await bob.accept(convOf(bob, id));
        await erin.decline(convOf(erin, id));
        expect(erin.conversation(id), isNull, reason: 'declining leaves nothing behind');
        await eventually(() => convOf(alice, id).members.where((m) => m.username == erinName).single.state == 'removed',
            what: 'the declined invitation to be finished');
        expect(convOf(alice, id).state, ConversationState.joined, reason: 'one decline does not end the group');
        await alice.send(convOf(alice, id), 'still here');
        await waitForText(bob, id, 'still here', 'bob');

        // Bob's second device: it waits, Bob approves it, and it then reads the group.
        final laptop = YapApp(core: core, store: MemoryStore(), serverUrl: server!, deviceLabel: 'Laptop');
        await laptop.login(bobName, password);
        expect(laptop.phase, Phase.awaitingApproval);
        await eventually(() => bob.pendingLinks.isNotEmpty, what: 'the approval request');
        await bob.approve(await bob.prepareApproval(bob.pendingLinks.first));
        await eventually(() => laptop.phase == Phase.signedIn, what: 'the laptop to be approved');
        await eventually(() => hasText(laptop, id, 'still here'), what: 'the group on the laptop');
        expect(laptop.conversation(id)!.isGroup, isTrue);
        await laptop.send(convOf(laptop, id), 'from my laptop');
        await waitForText(alice, id, 'from my laptop', 'alice');
        expect(convOf(alice, id).messages.singleWhere((m) => m.text == 'from my laptop').sender, bobName);

        alice.dispose();
        bob.dispose();
        erin.dispose();
        laptop.dispose();
      }), skip: skip, timeout: const Timeout(Duration(seconds: 240)));

  test('an account that refuses group invitations cannot be added, and the reason reaches the app',
      () => diagnosing(() async {
        final (alice, _, _) = await signUpApp(core, 'alice');
        final (bob, _, bobName) = await signUpApp(core, 'bob');
        final (carol, _, carolName) = await signUpApp(core, 'carol');
        final (frank, _, frankName) = await signUpApp(core, 'frank');
        await sql("UPDATE accounts SET allow_groups = 'nobody' WHERE username = '$frankName'");

        await expectLater(
          alice.startGroup([bobName, frankName], 'Nope'),
          throwsA(isA<ApiException>().having((e) => e.message, 'message', "this person can't be added")),
        );
        final id = await alice.startGroup([bobName, carolName], 'Fine');
        await eventually(() => bob.conversation(id) != null);
        await expectLater(
          alice.addMember(convOf(alice, id), frankName),
          throwsA(isA<ApiException>().having((e) => e.message, 'message', "this person can't be added")),
        );
        expect(convOf(alice, id).members.map((m) => m.username), isNot(contains(frankName)));
        expect(frank.conversation(id), isNull);

        alice.dispose();
        bob.dispose();
        carol.dispose();
        frank.dispose();
      }), skip: skip ?? (pgContainer == null ? 'needs the local runner (YAP_E2E_PG)' : null),
      timeout: const Timeout(Duration(seconds: 180)));

  test('a group holds 10 people, no more', () => diagnosing(() async {
    final (alice, _, _) = await signUpApp(core, 'alice');
    final others = <String>[];
    final apps = <YapApp>[];
    for (var i = 0; i < 9; i++) {
      final (app, _, name) = await signUpApp(core, 'member$i');
      apps.add(app);
      others.add(name);
    }
    // Eleven names are refused before anything is sent.
    await expectLater(alice.startGroup([...others, 'nobodyhere'], 'Too many'), throwsA(isA<ApiException>()));

    final id = await alice.startGroup(others, 'Full');
    expect(convOf(alice, id).members.where((m) => m.active), hasLength(10));

    final (extra, _, extraName) = await signUpApp(core, 'extra');
    await expectLater(
      alice.addMember(convOf(alice, id), extraName),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'this group is full')),
    );
    alice.dispose();
    for (final a in apps) {
      a.dispose();
    }
    extra.dispose();
  }), skip: skip, timeout: const Timeout(Duration(seconds: 420)));

  test('direct chats are unchanged next to groups', () => diagnosing(() async {
    final (alice, _, _) = await signUpApp(core, 'alice');
    final (bob, _, bobName) = await signUpApp(core, 'bob');
    final id = await alice.startConversation(bobName);
    await eventually(() => bob.conversation(id) != null);
    expect(bob.conversation(id)!.kind, 'dm');
    expect(bob.conversation(id)!.isGroup, isFalse);
    await bob.accept(bob.conversation(id)!);
    await eventually(() => alice.conversation(id)!.state == ConversationState.joined);
    alice.onDraftChanged(alice.conversation(id)!, 'dm draft');
    await eventually(() => bob.conversation(id)!.liveDraft == 'dm draft', what: 'the direct draft');
    expect(bob.conversation(id)!.typers.keys.toList(), [alice.username]);
    await alice.send(alice.conversation(id)!, 'dm draft');
    await eventually(() => bob.conversation(id)!.messages.isNotEmpty);
    expect(bob.conversation(id)!.messages.single.text, 'dm draft');
    alice.dispose();
    bob.dispose();
  }), skip: skip, timeout: const Timeout(Duration(seconds: 120)));
}
