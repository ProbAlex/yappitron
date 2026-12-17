// Chat-level actions: the home list (pins, filters), mute with a fake clock, mark unread, delete
// with undo, replay after a delete (on a new device), a delete that arrives from another device,
// and the migration of the old mute flag. The pure parts need no core; the rest use the real core
// over FFI (see calls_state_test.dart for the same setup).

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings.dart';

Conversation chat(
  String id,
  DateTime at, {
  ConversationState state = ConversationState.joined,
  bool group = false,
}) {
  final c = Conversation(
    id: id,
    peer: id,
    state: state,
    kind: group ? 'group' : 'dm',
  );
  if (state != ConversationState.invited) {
    c.addMessage(
      ChatMessage(seq: 1, mine: false, time: at, text: 'hi', sender: id),
    );
  }
  return c;
}

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  group('the home list (no core)', () {
    final t0 = DateTime(2026, 12, 17, 9);

    test('pinned chats come first, newest pin first, then the rest by last activity', () {
      final a = chat('a', t0);
      final b = chat('b', t0.add(const Duration(hours: 1)));
      final c = chat('c', t0.add(const Duration(hours: 2)));
      final settings = AppSettings(
        chatPrefs: {
          'a': const ChatPref(pinnedAt: 100),
          'b': const ChatPref(pinnedAt: 300),
        },
      );
      expect(
        [
          for (final x in orderChats([a, b, c], settings)) x.id,
        ],
        ['b', 'a', 'c'],
      );
      // Unpinned: last activity only, newest first.
      expect(
        [
          for (final x in orderChats([a, b, c], AppSettings())) x.id,
        ],
        ['c', 'b', 'a'],
      );
    });

    test('filters: all keeps the list order; unread counts a mark; groups and requests are separate', () {
      final a = chat('a', t0);
      final g = chat('g', t0.add(const Duration(hours: 1)), group: true);
      final r = chat(
        'r',
        t0.add(const Duration(hours: 2)),
        state: ConversationState.invited,
      );
      final unread = chat('u', t0.add(const Duration(hours: 3)))..unread = 2;
      final marked = chat('m', t0.add(const Duration(hours: 4)));
      final settings = AppSettings(
        chatPrefs: {'m': const ChatPref(markedUnread: true)},
      );
      final all = orderChats([a, g, r, unread, marked], settings);
      ids(List<Conversation> l) => [for (final c in l) c.id];
      expect(ids(filterChats(all, ChatFilter.all, settings)), ids(all));
      expect(ids(filterChats(all, ChatFilter.unread, settings)), ['m', 'u']);
      expect(ids(filterChats(all, ChatFilter.groups, settings)), ['g']);
      expect(ids(filterChats(all, ChatFilter.requests, settings)), ['r']);
    });

    test('a deleted chat is hidden until a visible message newer than the marker arrives', () {
      final c = chat('d', t0);
      final pref = const ChatPref(deletedUpTo: 1);
      expect(
        isChatDeleted(c, pref),
        isTrue,
        reason: 'nothing newer than the marker',
      );
      c.addMessage(
        ChatMessage(seq: 2, mine: false, time: t0, text: 'new', sender: 'd'),
      );
      expect(
        isChatDeleted(c, pref),
        isFalse,
        reason: 'a newer message revives it',
      );
      expect(
        isChatDeleted(c, const ChatPref()),
        isFalse,
        reason: 'no marker, never deleted',
      );
    });

    test('messages from a blocked person do not count as the chat preview or the activity', () {
      final c = chat('x', t0);
      c.addMessage(
        ChatMessage(
          seq: 2,
          mine: false,
          time: t0.add(const Duration(days: 1)),
          text: 'loud',
          sender: 'bob',
        ),
      );
      expect(lastVisibleMessage(c, blocked: {'bob'})!.text, 'hi');
      expect(isSenderBlocked(c.messages.last, {'bob'}), isTrue);
      expect(isSenderBlocked(c.messages.last, {}), isFalse);
    });

    test('a mute lasts until its time, and "until turned off" never ends', () {
      final until = const ChatPref(muteUntil: 1000);
      expect(until.isMutedAt(DateTime.fromMillisecondsSinceEpoch(999)), isTrue);
      expect(
        until.isMutedAt(DateTime.fromMillisecondsSinceEpoch(1000)),
        isFalse,
      );
      expect(const ChatPref(muteUntil: -1).isMutedAt(DateTime(2100)), isTrue);
      expect(const ChatPref().isMutedAt(DateTime(2100)), isFalse);
    });

    test(
      'the old mute flag is read from old copies but never written again',
      () {
        final old = ChatSettings.fromJson({'muted': true});
        expect(old.muted, isTrue);
        expect(old.toJson().containsKey('muted'), isFalse);
        expect(
          ChatSettings(muted: true).isDefault,
          isTrue,
          reason: 'a mute lives in chatPrefs now',
        );
      },
    );
  });

  group('chat actions with the real core', () {
    const id = '00000000-0000-4000-8000-0000000000c1';
    final gid = uuidBytes(id);
    late int alice, aliceNewDevice, bob;
    final key = Uint8List.fromList(List.generate(32, (i) => i + 7));

    setUp(() {
      alice = core.deviceNew('alice/a');
      aliceNewDevice = core.deviceNew('alice/a2');
      bob = core.deviceNew('bob/b');
      core.convCreate(alice, gid);
      final add = core.convAddMembers(alice, gid, [
        core.keyPackage(bob),
        core.keyPackage(aliceNewDevice),
      ]);
      core.convJoin(bob, add.welcome);
      core.convJoin(aliceNewDevice, add.welcome);
    });

    /// Bob's next message, as the server would store it in the log.
    Uint8List fromBob(String body, int at) => core.convEncrypt(
      bob,
      gid,
      Uint8List.fromList(utf8.encode(jsonEncode({'ts': at, 'body': body}))),
    );

    YapApp appFor(
      int device, {
      MemoryStore? store,
      DateTime Function()? clock,
    }) {
      final app = YapApp(
        core: core,
        store: store ?? MemoryStore(),
        serverUrl: 'http://127.0.0.1:9',
      );
      app.username = 'alice';
      app.debugSetDevice(device);
      app.debugSetLocalKey(key);
      app.deleteUndoWindow = const Duration(hours: 1);
      if (clock != null) app.clock = clock;
      app.debugAddConversation(
        Conversation(id: id, peer: 'bob', state: ConversationState.joined),
      );
      return app;
    }

    final t0 = DateTime.fromMillisecondsSinceEpoch(1800000000000);

    test(
      'delete, then undo: the chat is hidden at once and comes back untouched',
      () async {
        final store = MemoryStore();
        final app = appFor(alice, store: store);
        await app.debugApplyLogEntry(
          id,
          1,
          fromBob('one', t0.millisecondsSinceEpoch),
        );
        await app.debugApplyLogEntry(
          id,
          2,
          fromBob('two', t0.millisecondsSinceEpoch),
        );
        expect(app.chatList.map((c) => c.id), [id]);

        await app.deleteChat(id);
        expect(app.pendingDelete?.conversationId, id);
        expect(app.chatList, isEmpty, reason: 'hidden during the undo window');
        expect(
          await store.getBytes('pending_delete.alice'),
          isNotNull,
          reason: 'the intent is kept on this device',
        );

        app.undoDeleteChat();
        await Future<void>.delayed(Duration.zero);
        expect(app.pendingDelete, isNull);
        expect(
          await store.getBytes('pending_delete.alice'),
          isNull,
          reason: 'undo forgets the intent',
        );
        expect(app.chatList.map((c) => c.id), [id]);
        expect(app.conversation(id)!.messages, hasLength(2));
        expect(
          app.settings.prefOf(id).deletedUpTo,
          0,
          reason: 'nothing was synced',
        );
      },
    );

    test('a committed delete erases the history, and a newer message brings the chat back alone', () async {
      final app = appFor(alice);
      await app.debugApplyLogEntry(
        id,
        1,
        fromBob('one', t0.millisecondsSinceEpoch),
      );
      await app.debugApplyLogEntry(
        id,
        2,
        fromBob('two', t0.millisecondsSinceEpoch),
      );

      await app.deleteChat(id);
      await app.commitDelete(id);
      final c = app.conversation(id)!;
      expect(c.messages, isEmpty);
      expect(app.settings.prefOf(id).deletedUpTo, 2);
      expect(app.chatList, isEmpty);

      // Old messages arriving again (replay) are dropped, a newer one is kept.
      await app.debugApplyLogEntry(
        id,
        3,
        fromBob('three', t0.millisecondsSinceEpoch),
      );
      expect(c.messages.map((m) => m.text), ['three']);
      expect(c.unread, 1);
      expect(app.chatList.map((x) => x.id), [id]);
    });

    test('on a new device, the log replays old messages of a deleted chat and they do not return', () async {
      // The account's other device deleted the chat; the synced settings arrive first.
      final app = appFor(aliceNewDevice);
      await app.debugApplyRemoteSettings(
        AppSettings(chatPrefs: {id: const ChatPref(deletedUpTo: 2)}),
      );
      final c = app.conversation(id)!;
      await app.debugApplyLogEntry(
        id,
        1,
        fromBob('one', t0.millisecondsSinceEpoch),
      );
      await app.debugApplyLogEntry(
        id,
        2,
        fromBob('two', t0.millisecondsSinceEpoch),
      );
      expect(c.messages, isEmpty, reason: 'not added');
      expect(c.lastSeq, 2, reason: 'the log position still moves on');
      expect(c.unread, 0, reason: 'not counted');
      expect(app.chatList, isEmpty);

      await app.debugApplyLogEntry(
        id,
        3,
        fromBob('three', t0.millisecondsSinceEpoch),
      );
      expect(c.messages.map((m) => m.text), ['three']);
      expect(app.chatList.map((x) => x.id), [id]);
    });

    test('a delete made on another device erases the local copy when the settings arrive', () async {
      final app = appFor(alice);
      await app.debugApplyLogEntry(
        id,
        1,
        fromBob('one', t0.millisecondsSinceEpoch),
      );
      await app.debugApplyLogEntry(
        id,
        2,
        fromBob('two', t0.millisecondsSinceEpoch),
      );
      expect(app.conversation(id)!.messages, hasLength(2));

      await app.debugApplyRemoteSettings(
        AppSettings(
          version: 4,
          chatPrefs: {id: const ChatPref(deletedUpTo: 2)},
        ),
      );
      expect(app.conversation(id)!.messages, isEmpty);
      expect(app.chatList, isEmpty);
    });

    test('a pinned chat that is deleted comes back unpinned', () async {
      final app = appFor(alice);
      await app.pinChat(id);
      await app.debugApplyLogEntry(
        id,
        1,
        fromBob('one', t0.millisecondsSinceEpoch),
      );
      await app.deleteChat(id);
      await app.commitDelete(id);
      expect(app.settings.prefOf(id).isPinned, isFalse);
    });

    test('mute with a duration ends on a fake clock; until turned off never ends; the push map follows', () async {
      var now = DateTime(2026, 12, 17, 10);
      final app = appFor(alice, clock: () => now);
      var pushChanges = 0;
      final sub = app.pushMuteChanged.listen((_) => pushChanges++);

      await app.muteChat(id, const Duration(hours: 1));
      expect(app.isMuted(id), isTrue);
      expect(app.pushMuteMap(), {
        id: now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      });
      now = now.add(const Duration(hours: 1));
      expect(app.isMuted(id), isFalse, reason: 'the hour is over');
      expect(app.pushMuteMap(), isEmpty);

      await app.muteChat(id, null);
      now = now.add(const Duration(days: 365));
      expect(app.isMuted(id), isTrue);
      expect(app.pushMuteMap(), {id: -1});
      await app.unmuteChat(id);
      expect(app.isMuted(id), isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(pushChanges, 3);
      await sub.cancel();
    });

    test('pins order the list, newest pin first, and unpinning restores activity order', () async {
      var now = t0;
      final app = appFor(alice, clock: () => now);
      app.debugAddConversation(
        Conversation(id: 'other', peer: 'cy', state: ConversationState.joined)
          ..addMessage(
            ChatMessage(
              seq: 1,
              mine: false,
              time: t0.add(const Duration(days: 1)),
              text: 'hey',
              sender: 'cy',
            ),
          ),
      );
      await app.debugApplyLogEntry(
        id,
        1,
        fromBob('one', t0.millisecondsSinceEpoch),
      );
      expect(app.chatList.map((c) => c.id), ['other', id]);

      now = t0.add(const Duration(minutes: 1));
      await app.pinChat(id);
      expect(app.chatList.map((c) => c.id), [id, 'other']);
      now = t0.add(const Duration(minutes: 2));
      await app.pinChat('other');
      expect(app.chatList.map((c) => c.id), [
        'other',
        id,
      ], reason: 'the newer pin is first');
      await app.unpinChat('other');
      expect(app.chatList.map((c) => c.id), [id, 'other']);
    });

    test(
      'mark unread shows in the unread filter; opening the chat clears it',
      () async {
        final app = appFor(alice);
        await app.markChatUnread(id);
        expect(app.chatsFor(ChatFilter.unread).map((c) => c.id), [id]);
        app.markRead(app.conversation(id)!);
        await Future<void>.delayed(Duration.zero);
        expect(app.settings.prefOf(id).markedUnread, isFalse);
        expect(app.chatsFor(ChatFilter.unread), isEmpty);
      },
    );

    test('changes to one chat are synced per chat, so two devices do not overwrite each other', () async {
      final app = appFor(alice);
      await app.pinChat(id);
      expect(app.debugDirtySettingKeys, {'chats/$id'});

      final other = 'other-chat';
      await app.debugApplyRemoteSettings(
        AppSettings(
          chatPrefs: {
            other: const ChatPref(pinnedAt: 5),
            id: const ChatPref(deletedUpTo: 0),
          },
        ),
      );
      expect(
        app.settings.prefOf(other).pinnedAt,
        5,
        reason: 'a remote change to another chat arrives',
      );
      expect(
        app.settings.prefOf(id).isPinned,
        isTrue,
        reason: 'my own unsent pin is kept',
      );
      expect(app.debugDirtySettingKeys, {'chats/$id'});
    });

    test('a delete marker is never lost to an older copy', () async {
      final app = appFor(alice);
      await app.debugApplyRemoteSettings(
        AppSettings(chatPrefs: {id: const ChatPref(deletedUpTo: 9)}),
      );
      await app.debugApplyRemoteSettings(
        AppSettings(chatPrefs: {id: const ChatPref(pinnedAt: 3)}),
      );
      expect(app.settings.prefOf(id).deletedUpTo, 9);
    });

    test('the old mute flag is migrated into the synced settings once and then cleared', () async {
      final app = appFor(alice);
      final c = app.conversation(id)!..chat.muted = true;
      await app.migrateLegacyMutes();
      expect(app.isMuted(id), isTrue);
      expect(app.settings.prefOf(id).muteUntil, -1);
      expect(c.chat.muted, isFalse);
      expect(jsonEncode(c.metaJson()), isNot(contains('muted')));
      await app.migrateLegacyMutes();
      expect(
        app.settings.prefOf(id).muteUntil,
        -1,
        reason: 'nothing left to migrate',
      );
    });
  });
}
