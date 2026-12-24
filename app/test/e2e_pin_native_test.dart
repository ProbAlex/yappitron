// Native end-to-end test for pinned messages: two real accounts over the Rust core and a real
// gateway. One pins a message, the other receives the pin, a restart keeps it, and unpinning
// reaches both sides. Skipped when the environment is not set (see e2e/run.sh).

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';

import 'e2e_support.dart';

void main() {
  test('a pin reaches the other person, survives a restart, and unpinning reaches both', () async {
    final core = await openCore();
    final (alice, aliceStore, aliceName) = await signUpApp(core, 'alice');
    final (bob, _, bobName) = await signUpApp(core, 'bob');

    final convId = await alice.startConversation(bobName);
    await eventually(() => bob.conversation(convId) != null, what: 'the chat request');
    await bob.accept(bob.conversation(convId)!);
    await eventually(() => alice.conversation(convId)!.state == ConversationState.joined, what: 'joined');

    final a = alice.conversation(convId)!;
    final b = bob.conversation(convId)!;
    await alice.send(a, 'pin this message');
    await eventually(() => b.messages.any((m) => m.text == 'pin this message'), what: 'the message');
    final seq = b.messages.firstWhere((m) => m.text == 'pin this message').seq;

    // Bob pins Alice's message. Alice receives the control and sees it pinned too.
    await bob.setMessagePinned(convId, seq, true);
    expect(b.messageAt(seq)!.pinned, isTrue);
    expect(bob.pinnedMessages(convId).map((m) => m.seq), [seq]);
    await eventually(() => a.messageAt(seq)?.pinned == true, what: 'the pin on Alice\'s device');
    expect(alice.pinnedMessages(convId).map((m) => m.seq), [seq]);
    expect(a.messages.length, 1, reason: 'the control is never shown as a message');
    expect(b.messages.length, 1, reason: 'the control is never shown as a message');

    // A restart of Alice's app keeps the pin in the saved conversation record.
    alice.dispose();
    final alice2 = YapApp(
      core: core,
      store: aliceStore,
      serverUrl: server!,
      deviceLabel: 'Test device',
    )
      // ignore: avoid_print
      ..onBackgroundError = (e, st) => print('[$aliceName] background error: $e\n$st');
    await alice2.boot();
    expect(alice2.phase, Phase.signedIn);
    final restored = alice2.conversation(convId)!;
    expect(restored.messageAt(seq)!.pinned, isTrue);
    expect(alice2.pinnedMessages(convId).map((m) => m.seq), [seq]);

    // Alice unpins it; Bob sees the unpin.
    await alice2.setMessagePinned(convId, seq, false);
    expect(alice2.conversation(convId)!.messageAt(seq)!.pinned, isFalse);
    expect(alice2.pinnedMessages(convId), isEmpty);
    await eventually(() => b.messageAt(seq)?.pinned == false, what: 'the unpin on Bob\'s device');
    expect(bob.pinnedMessages(convId), isEmpty);

    alice2.dispose();
    bob.dispose();
  }, skip: e2eSkipReason, timeout: const Timeout(Duration(minutes: 2)));
}
