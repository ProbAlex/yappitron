// The settings model: JSON round trips, tolerance for old and unknown values, and how a chat's
// overrides resolve against the global settings. No core needed.

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings.dart';

void main() {
  chatPrefTests();
  group('AppSettings JSON', () {
    test('a full round trip keeps every value', () {
      final s = AppSettings(
        typingMode: TypingMode.indicator,
        sendDelivered: false,
        sendRead: false,
        linkPreviews: true,
        stripPhotoMetadata: false,
        disappearAfterSeconds: 3600,
        theme: ThemePreference.dark,
        textScale: 1.25,
        reduceMotion: true,
        enterToSend: false,
        callsStartWithCamera: true,
        callsStartWithMic: false,
        renderMarkdown: false,
        confirmLinks: false,
      );
      final back = AppSettings.fromJson(s.toJson(), version: 7);
      expect(back.toJson(), s.toJson());
      expect(back.version, 7, reason: 'the version is not part of the JSON');
    });

    test('defaults are what a fresh install shows', () {
      final j = AppSettings().toJson();
      final d = AppSettings.fromJson(j);
      expect(d.typingMode, TypingMode.preview);
      expect(d.sendDelivered, isTrue);
      expect(d.sendRead, isTrue);
      expect(d.linkPreviews, isFalse, reason: 'link previews are off until the person turns them on');
      expect(d.textScale, 1.0);
      expect(d.theme, ThemePreference.system);
    });

    test('missing keys fall back to the defaults', () {
      final s = AppSettings.fromJson({});
      expect(s.toJson(), AppSettings().toJson());
    });

    test('the automatic download rules are not part of the synced settings any more', () {
      final j = AppSettings(stripPhotoMetadata: false).toJson();
      expect(j.containsKey('dlImages'), isFalse);
      expect(j.containsKey('dlVideos'), isFalse);
      expect(j.containsKey('dlFilesMb'), isFalse);
    });

    test('an old copy with the download rules still loads, and its values are kept for one import', () {
      final s = AppSettings.fromJson({'dlImages': false, 'dlVideos': true, 'dlFilesMb': 25, 'typing': 'off'});
      expect(s.typingMode, TypingMode.off);
      expect(s.legacyAutoLoad, (images: false, videos: true, filesMb: 25));
      expect(AppSettings.fromJson({'typing': 'off'}).legacyAutoLoad, isNull);
      expect(s.toJson().containsKey('dlImages'), isFalse, reason: 'never written back');
    });

    test('unknown keys are ignored (a newer app wrote them)', () {
      final s = AppSettings.fromJson({'typing': 'off', 'futureThing': [1, 2, 3], 'theme': 'dark'});
      expect(s.typingMode, TypingMode.off);
      expect(s.theme, ThemePreference.dark);
      expect(s.toJson().containsKey('futureThing'), isFalse);
    });

    test('unknown enum values fall back to the defaults instead of failing', () {
      final s = AppSettings.fromJson({'typing': 'shouting', 'theme': 'sepia'});
      expect(s.typingMode, TypingMode.preview);
      expect(s.theme, ThemePreference.system);
    });

    test('wrong types are ignored', () {
      final s = AppSettings.fromJson({'delivered': 'yes', 'scale': 'big'});
      expect(s.sendDelivered, isTrue);
      expect(s.textScale, 1.0);
    });

    test('an older build wrote an integer text scale, and out of range values are clamped', () {
      expect(AppSettings.fromJson({'scale': 1}).textScale, 1.0);
      expect(AppSettings.fromJson({'scale': 9}).textScale, 1.6);
      expect(AppSettings.fromJson({'scale': 0.1}).textScale, 0.8);
    });

    test('copy() is independent of the original', () {
      final a = AppSettings(version: 3);
      final b = a.copy()..typingMode = TypingMode.off;
      expect(a.typingMode, TypingMode.preview);
      expect(b.version, 3);
    });
  });

  group('ChatSettings', () {
    test('a default chat has no overrides and writes nothing', () {
      final c = ChatSettings();
      expect(c.isDefault, isTrue);
      expect(c.toJson(), isEmpty);
    });

    test('overrides round-trip, and null means inherit', () {
      final c = ChatSettings(typingMode: TypingMode.off, sendRead: false, disappearAfterSeconds: 30);
      final back = ChatSettings.fromJson(c.toJson());
      expect(back.typingMode, TypingMode.off);
      expect(back.sendDelivered, isNull);
      expect(back.sendRead, isFalse);
      expect(back.disappearAfterSeconds, 30);
      expect(ChatSettings.fromJson(null).isDefault, isTrue);
      // Mutes moved to the synced ChatPref. The old flag is still read (for the one-time migration)
      // but not written any more.
      expect(ChatSettings.fromJson({'muted': true}).muted, isTrue);
      expect(ChatSettings(muted: true).toJson().containsKey('muted'), isFalse);
    });

    test('garbage in a stored chat is ignored', () {
      final c = ChatSettings.fromJson({'typing': 'loud', 'delivered': 1, 'timer': 'soon', 'muted': 'yes'});
      expect(c.isDefault, isTrue);
    });
  });

  group('effective settings', () {
    test('a chat override wins, and null inherits the global value', () {
      final global = AppSettings(typingMode: TypingMode.preview, sendRead: true, disappearAfterSeconds: 0);
      final inherit = ChatSettings();
      expect(global.typingFor(inherit), TypingMode.preview);
      expect(global.readFor(inherit), isTrue);
      expect(global.timerFor(inherit), 0);

      final override = ChatSettings(typingMode: TypingMode.indicator, sendRead: false, disappearAfterSeconds: 300);
      expect(global.typingFor(override), TypingMode.indicator);
      expect(global.readFor(override), isFalse);
      expect(global.timerFor(override), 300);
    });

    test('an override of false is still an override, not a missing value', () {
      final global = AppSettings(sendDelivered: true);
      expect(global.deliveredFor(ChatSettings(sendDelivered: false)), isFalse);
      expect(global.deliveredFor(ChatSettings()), isTrue);
    });
  });

  group('conversation metadata keeps the chat settings on this device', () {
    test('a conversation round-trips its overrides through its stored meta', () {
      final c = Conversation(
        id: 'c1',
        peer: 'bob',
        state: ConversationState.joined,
        chat: ChatSettings(typingMode: TypingMode.off),
      );
      final back = Conversation.fromMeta(c.metaJson());
      expect(back.chat.typingMode, TypingMode.off);
      expect(back.chat.muted, isFalse, reason: 'the old flag is not written any more');
    });

    test('clearMessages empties the chat but keeps its sequence numbers known', () {
      final c = Conversation(id: 'c1', peer: 'bob', state: ConversationState.joined)..unread = 3;
      c.addMessage(ChatMessage(seq: 1, mine: false, time: DateTime(2026), text: 'hi'));
      c.clearMessages();
      expect(c.messages, isEmpty);
      expect(c.unread, 0);
      c.addMessage(ChatMessage(seq: 1, mine: false, time: DateTime(2026), text: 'again'));
      expect(c.messages, isEmpty, reason: 'a replayed message must not come back');
    });
  });
}

void chatPrefTests() {
  group('v3 settings fields', () {
    test('new keys round-trip and old blobs still load', () {
      final s = AppSettings(
        accent: 'dusk',
        photoQuality: PhotoQuality.original,
        notifyDesktop: true,
        notifyShowSender: true,
        sounds: true,
        haptics: false,
        chatPrefs: {'c1': const ChatPref(pinnedAt: 5, muteUntil: -1, deletedUpTo: 9, markedUnread: true)},
      );
      final back = AppSettings.fromJson(s.toJson());
      expect(back.accent, 'dusk');
      expect(back.photoQuality, PhotoQuality.original);
      expect(back.notifyDesktop && back.notifyShowSender && back.sounds, isTrue);
      expect(back.haptics, isFalse);
      final p = back.prefOf('c1');
      expect((p.pinnedAt, p.muteUntil, p.deletedUpTo, p.markedUnread), (5, -1, 9, true));
      final old = AppSettings.fromJson({'typing': 'off'});
      expect(old.accent, 'tidepool');
      expect(old.photoQuality, PhotoQuality.standard);
      expect(old.chatPrefs, isEmpty);
      expect(old.prefOf('x').isDefault, isTrue);
    });
    test('mute until a time, then it ends', () {
      final now = DateTime.fromMillisecondsSinceEpoch(1000);
      expect(const ChatPref(muteUntil: 2000).isMutedAt(now), isTrue);
      expect(const ChatPref(muteUntil: 500).isMutedAt(now), isFalse);
      expect(const ChatPref(muteUntil: -1).isMutedAt(now), isTrue);
      expect(const ChatPref().isMutedAt(now), isFalse);
    });
  });
}
