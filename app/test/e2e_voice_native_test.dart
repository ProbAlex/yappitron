// Native end-to-end test for voice messages: a real sign-up on both sides, a real upload through the
// gateway, and playback bytes that come back identical. The recorder and the player are not used
// (there is no microphone or speaker in a test); the clip is a fake, with real metadata.
// Run by `e2e/run.sh` (see the file list there). Skipped when the environment is not set.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/audio/peaks.dart';
import 'package:yappitron/src/audio/voice_recorder.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';

import 'e2e_support.dart';

void main() {
  final skip = (server == null || (mailFile == null && resendKey == null))
      ? 'set YAP_E2E_SERVER and YAP_E2E_MAIL_FILE or YAP_E2E_RESEND_KEY (see e2e/run.sh)'
      : null;

  test('a voice message arrives as a voice message and plays back the same bytes', () async {
    final core = await openCore();

    final (alice, _, aliceName) = await signUpApp(core, 'alice');
    final (bob, _, bobName) = await signUpApp(core, 'bob');

    final convId = await alice.startConversation(bobName);
    await eventually(() => bob.conversation(convId) != null, what: 'the request');
    await bob.accept(bob.conversation(convId)!);

    // A fake clip: 2 seconds of "audio" (any bytes will do for the transport), with real peaks.
    final bytes = Uint8List.fromList(List<int>.generate(4000, (i) => (i * 31) % 251));
    final levels = [for (var i = 0; i < 40; i++) (i % 10) / 10];
    final clip = VoiceClip(
      bytes: bytes,
      mime: 'audio/mp4;codecs=mp4a.40.2',
      durationMs: 2000,
      peaks: peaksFromLevels(levels),
    );
    await alice.sendVoice(alice.conversation(convId)!, clip);

    await eventually(() => bob.conversation(convId)!.messages.any((m) => m.attachments.isNotEmpty), what: 'the voice message');
    final message = bob.conversation(convId)!.messages.lastWhere((m) => m.attachments.isNotEmpty);
    expect(message.text, '', reason: 'a voice message has an empty body');
    expect(message.sender, aliceName);

    final voice = message.attachments.single;
    expect(voice.isVoice, isTrue);
    expect(voice.kind, AttachmentKind.voice);
    expect(voice.mime, 'audio/mp4');
    expect(voice.name, 'Voice message.m4a');
    expect(voice.durationMs, 2000);
    expect(voice.peaks, clip.peaks);
    expect(message.summary, 'Voice message');

    final played = await bob.loadVoice(voice);
    expect(played, bytes, reason: 'the bytes that come back are the bytes that were recorded');

    // Played marks: not played until marked, and marked on this device only.
    expect(bob.isPlayed(convId, message.seq), isFalse);
    expect(bob.nextUnplayedVoice(convId, 0)?.message.seq, message.seq);
    await bob.markPlayed(convId, message.seq);
    expect(bob.isPlayed(convId, message.seq), isTrue);
    expect(bob.nextUnplayedVoice(convId, 0), isNull);
    // The mark is local: Alice's record has no played mark for Bob's copy (her own messages count as played by rule).
    expect(alice.conversation(convId)!.playedVoice, isEmpty, reason: 'the mark is local to the device that played it');

    // The sender's own copy is a voice message too, and counts as played.
    final mine = alice.conversation(convId)!.messages.lastWhere((m) => m.attachments.isNotEmpty);
    expect(mine.attachments.single.isVoice, isTrue);
    expect(alice.isPlayed(convId, mine.seq), isTrue);
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
}
