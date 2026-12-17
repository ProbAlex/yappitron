// Voice messages without a server: the attachment fields, the limits, the format choice, the
// player rules and the fakes. The real core and the server are in e2e_voice_native_test.dart.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/audio/peaks.dart';
import 'package:yappitron/src/audio/voice_limits.dart';
import 'package:yappitron/src/audio/voice_player.dart';
import 'package:yappitron/src/audio/voice_recorder.dart';
import 'package:yappitron/src/state/models.dart';

import 'voice_fakes.dart';

Map<String, dynamic> _voiceJson({Object? kd = 'voice', Object? du = 4200, Object? pk, String mime = 'audio/mp4'}) {
  final key = base64Url.encode(Uint8List(32)).replaceAll('=', '');
  return {
    'id': 'blob-1',
    'k': key,
    'n': 'Voice message.m4a',
    'm': mime,
    's': 1234,
    if (kd != null) 'kd': kd,
    if (du != null) 'du': du,
    'pk': ?pk,
  };
}

List<int> _peaks([int v = 100]) => List.filled(voicePeakCount, v);

void main() {
  group('Attachment voice fields', () {
    test('a voice attachment round-trips through JSON with the exact keys of 10.2', () {
      final a = Attachment(
        id: 'b',
        key: Uint8List(32),
        name: 'Voice message.m4a',
        mime: 'audio/mp4',
        size: 99,
        voice: true,
        durationMs: 4200,
        peaks: _peaks(7),
      );
      final j = a.toJson();
      expect(j['kd'], 'voice');
      expect(j['du'], 4200);
      expect(j['pk'], _peaks(7));
      final back = Attachment.tryFromJson(jsonDecode(jsonEncode(j)))!;
      expect(back.isVoice, isTrue);
      expect(back.kind, AttachmentKind.voice);
      expect(back.durationMs, 4200);
      expect(back.peaks, _peaks(7));
      expect(back.mime, 'audio/mp4');
    });

    test('an ordinary attachment writes none of the voice keys', () {
      final a = Attachment(id: 'b', key: Uint8List(32), name: 'x.m4a', mime: 'audio/mp4', size: 1, durationMs: 5);
      final j = a.toJson();
      expect(j.containsKey('kd'), isFalse);
      expect(j.containsKey('du'), isFalse);
      expect(j.containsKey('pk'), isFalse);
      expect(a.isVoice, isFalse);
      expect(a.kind, AttachmentKind.audio);
    });

    test('an old-shape attachment (no voice keys) reads as a plain audio file', () {
      final a = Attachment.tryFromJson(_voiceJson(kd: null, du: null))!;
      expect(a.isVoice, isFalse);
      expect(a.kind, AttachmentKind.audio);
      expect(a.durationMs, isNull);
      expect(a.peaks, isNull);
    });

    test('a voice mark on a non-audio attachment is ignored, the attachment is kept', () {
      final a = Attachment.tryFromJson(_voiceJson(mime: 'image/png'))!;
      expect(a.isVoice, isFalse);
      expect(a.kind, AttachmentKind.image);
    });

    test('an unknown kind value is not a voice message', () {
      final a = Attachment.tryFromJson(_voiceJson(kd: 'sticker', pk: _peaks()))!;
      expect(a.isVoice, isFalse);
      expect(a.peaks, isNull);
    });

    test('a bad du is ignored and the rest of the attachment is kept', () {
      for (final du in [-1, 4.5, '4200', true, [1]]) {
        final a = Attachment.tryFromJson(_voiceJson(du: du, pk: _peaks()))!;
        expect(a.isVoice, isTrue, reason: 'du=$du');
        expect(a.durationMs, isNull, reason: 'du=$du');
        expect(a.peaks, _peaks(), reason: 'du=$du');
      }
    });

    test('an over-long du is clamped to five minutes', () {
      final a = Attachment.tryFromJson(_voiceJson(du: 9999999))!;
      expect(a.durationMs, maxVoiceMs);
    });

    test('a zero du is kept (a recording of nothing is not sent, but reading one is harmless)', () {
      expect(Attachment.tryFromJson(_voiceJson(du: 0))!.durationMs, 0);
    });

    test('a malformed pk (wrong length, not a list, non-integer entries) is ignored, not the attachment', () {
      final bad = <Object?>[
        [for (var i = 0; i < 63; i++) 1], // too short
        [for (var i = 0; i < 65; i++) 1], // too long
        'not a list',
        {'0': 1},
        [for (var i = 0; i < 63; i++) 1, 1.5], // a double in the list
        [for (var i = 0; i < 63; i++) 1, '7'], // a string in the list
        [for (var i = 0; i < 63; i++) 1, null],
      ];
      for (final pk in bad) {
        final a = Attachment.tryFromJson(_voiceJson(pk: pk))!;
        expect(a.isVoice, isTrue, reason: 'pk=$pk');
        expect(a.peaks, isNull, reason: 'pk=$pk');
        expect(a.size, 1234);
      }
    });

    test('peak values outside 0..255 are clamped', () {
      final pk = [for (var i = 0; i < 64; i++) i == 0 ? -5 : (i == 1 ? 999 : 128)];
      final a = Attachment.tryFromJson(_voiceJson(pk: pk))!;
      expect(a.peaks!.first, 0);
      expect(a.peaks![1], 255);
      expect(a.peaks![2], 128);
    });

    test('a whole attachment with a bad key still fails, as before', () {
      final j = _voiceJson(pk: _peaks());
      j['k'] = 'short';
      expect(Attachment.tryFromJson(j), isNull);
    });

    test('a message summary says voice message', () {
      final m = ChatMessage(
        seq: 1,
        mine: false,
        time: DateTime(2026),
        text: '',
        attachments: [Attachment.tryFromJson(_voiceJson(pk: _peaks()))!],
      );
      expect(m.summary, 'Voice message');
    });

    test('a voice message keeps its own list of played sequence numbers in conversation meta', () {
      final c = Conversation(id: 'c', peer: 'bo', state: ConversationState.joined, playedVoice: {4, 9});
      final back = Conversation.fromMeta(jsonDecode(jsonEncode(c.metaJson())) as Map<String, dynamic>);
      expect(back.playedVoice, {4, 9});
      final none = Conversation.fromMeta({...c.metaJson()}..remove('played'));
      expect(none.playedVoice, isEmpty);
      final bad = Conversation.fromMeta({...c.metaJson(), 'played': [1, 'x', null, 2]});
      expect(bad.playedVoice, {1, 2});
    });
  });

  group('limits', () {
    test('the numbers are the ones in docs/V3_PLAN.md 10.2', () {
      expect(minVoiceMs, 1000);
      expect(maxVoiceMs, 5 * 60 * 1000);
      expect(maxVoiceBytes, 8 * 1024 * 1024);
      expect(voicePeakCount, 64);
    });
  });

  group('recording format', () {
    // Support tables as the browsers report them (MediaRecorder.isTypeSupported).
    bool Function(String) table(Set<String> supported) => supported.contains;

    test('Safari (AAC in MP4 only) gets MP4 with the AAC codec first', () {
      final safari = table({'audio/mp4', 'audio/mp4;codecs=mp4a.40.2'});
      expect(pickRecorderMime(safari), 'audio/mp4;codecs=mp4a.40.2');
    });

    test('Safari without the codec string still gets plain MP4', () {
      expect(pickRecorderMime(table({'audio/mp4'})), 'audio/mp4');
    });

    test('Chrome (WebM and MP4) gets MP4 when it can, WebM Opus otherwise', () {
      expect(pickRecorderMime(table({'audio/webm;codecs=opus', 'audio/mp4', 'audio/mp4;codecs=mp4a.40.2'})),
          'audio/mp4;codecs=mp4a.40.2');
      expect(pickRecorderMime(table({'audio/webm;codecs=opus'})), 'audio/webm;codecs=opus');
    });

    test('Firefox (Ogg and WebM Opus) gets WebM Opus before Ogg', () {
      expect(pickRecorderMime(table({'audio/ogg;codecs=opus', 'audio/webm;codecs=opus'})), 'audio/webm;codecs=opus');
    });

    test('an Ogg-only browser gets Ogg Opus', () {
      expect(pickRecorderMime(table({'audio/ogg;codecs=opus'})), 'audio/ogg;codecs=opus');
    });

    test('a browser with no known type gets null (the browser default)', () {
      expect(pickRecorderMime(table({'video/mp4'})), isNull);
      expect(pickRecorderMime(table(const {})), isNull);
    });

    test('the order is always MP4 AAC, MP4, WebM Opus, Ogg Opus', () {
      final seen = <String>[];
      pickRecorderMime((m) {
        seen.add(m);
        return false;
      });
      expect(seen, [
        'audio/mp4;codecs=mp4a.40.2',
        'audio/mp4',
        'audio/webm;codecs=opus',
        'audio/ogg;codecs=opus',
      ]);
    });

    test('the stored mime keeps MP4 plain and the Opus codec on WebM and Ogg', () {
      expect(voiceMimeFor('audio/mp4;codecs=mp4a.40.2'), 'audio/mp4');
      expect(voiceMimeFor('AUDIO/MP4'), 'audio/mp4');
      expect(voiceMimeFor('audio/webm;codecs=opus'), 'audio/webm;codecs=opus');
      expect(voiceMimeFor('audio/ogg; codecs=opus'), 'audio/ogg; codecs=opus');
      expect(voiceMimeFor(''), 'audio/webm;codecs=opus');
    });

    test('the file name follows the mime type', () {
      expect(voiceFileName('audio/mp4'), 'Voice message.m4a');
      expect(voiceFileName('audio/webm;codecs=opus'), 'Voice message.webm');
      expect(voiceFileName('audio/ogg;codecs=opus'), 'Voice message.ogg');
      expect(voiceFileName('audio/unknown'), 'Voice message.audio');
    });
  });

  group('player rules', () {
    test('canPlay accepts the families the recorders produce and nothing else', () {
      expect(VoicePlayer.canPlay('audio/mp4'), isTrue);
      expect(VoicePlayer.canPlay('audio/mp4;codecs=mp4a.40.2'), isTrue);
      expect(VoicePlayer.canPlay('audio/webm;codecs=opus'), isTrue);
      expect(VoicePlayer.canPlay('audio/ogg;codecs=opus'), isTrue);
      expect(VoicePlayer.canPlay('image/png'), isFalse);
      expect(VoicePlayer.canPlay('application/octet-stream'), isFalse);
      expect(VoicePlayer.canPlay(''), isFalse);
    });

    test('playedEnough is true at 90 % and not before', () {
      const total = Duration(seconds: 10);
      expect(playedEnough(const Duration(seconds: 8), total), isFalse);
      expect(playedEnough(const Duration(milliseconds: 8999), total), isFalse);
      expect(playedEnough(const Duration(seconds: 9), total), isTrue);
      expect(playedEnough(total, total), isTrue);
    });

    test('playedEnough never counts an unknown length', () {
      expect(playedEnough(const Duration(seconds: 5), Duration.zero), isFalse);
    });

    test('only the rates 1, 1.5 and 2 are allowed', () {
      expect(playbackRates, [1.0, 1.5, 2.0]);
      expect(() => checkPlaybackRate(1.25), throwsArgumentError);
      expect(() => checkPlaybackRate(0.5), throwsArgumentError);
      checkPlaybackRate(1.5);
    });
  });

  group('VoiceError', () {
    test('every kind has a plain message', () {
      for (final k in VoiceErrorKind.values) {
        expect(VoiceError(k).message, isNotEmpty);
      }
      expect(VoiceError(VoiceErrorKind.permissionDenied).message, contains('microphone'));
    });
  });

  group('fakes', () {
    test('the fake recorder returns a clip with peaks for what it heard', () async {
      final rec = FakeVoiceRecorder(bytes: [1, 2, 3, 4]);
      await rec.start();
      for (var i = 0; i < 40; i++) {
        rec.hear(0.5);
      }
      rec.advance(const Duration(seconds: 2));
      final clip = (await rec.stop())!;
      expect(clip.bytes, [1, 2, 3, 4]);
      expect(clip.durationMs, 2000);
      expect(clip.peaks, hasLength(64));
      expect(clip.peaks.every((p) => p == 128), isTrue);
      expect(rec.running, isFalse);
    });

    test('a fake recorder denied the microphone throws the typed error', () async {
      final rec = FakeVoiceRecorder(denyPermission: true);
      await expectLater(rec.start(), throwsA(isA<VoiceError>().having((e) => e.kind, 'kind', VoiceErrorKind.permissionDenied)));
    });

    test('the fake player refuses a type it cannot play and reports unsupported', () async {
      final p = FakePlayerProbe();
      await p.player.load([1], 'image/png');
      expect(p.player.state, PlayerState.unsupported);
      await p.player.load([1], 'audio/mp4', knownDuration: const Duration(seconds: 6));
      expect(p.player.state, PlayerState.ready);
      expect(p.player.duration, const Duration(seconds: 6));
      await p.player.setRate(2);
      expect(p.player.rate, 2);
      await p.player.dispose();
    });
  });

  group('peaks from levels stay in step with the recorder', () {
    test('a recorder clip has exactly the peaks peaksFromLevels gives', () async {
      final levels = [for (var i = 0; i < 300; i++) (i % 9) / 8.0];
      final rec = FakeVoiceRecorder();
      await rec.start();
      levels.forEach(rec.hear);
      final clip = (await rec.stop())!;
      expect(clip.peaks, peaksFromLevels(levels));
    });
  });
}

/// Keeps the fake player's streams in one place for the test above.
class FakePlayerProbe {
  final player = FakeVoicePlayer();
}
