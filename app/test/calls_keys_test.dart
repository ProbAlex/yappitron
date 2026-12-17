// Call keys over the real core: members derive the same key for an epoch, a member removed from
// the group cannot derive the next one, and the key index is epoch % 16.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/calls/call_keys.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/codec.dart';
import 'package:yappitron/src/core/yap_core.dart';

void main() {
  group('call ids and indices (pure)', () {
    test('an epoch maps to key slot epoch % 16', () {
      expect(callKeyIndex(0), 0);
      expect(callKeyIndex(15), 15);
      expect(callKeyIndex(16), 0);
      expect(callKeyIndex(37), 5);
    });

    test('a call id round-trips as unpadded base64url of 16 to 32 bytes', () {
      final id = newCallId();
      expect(id.contains('='), isFalse);
      expect(decodeCallId(id)!.length, 16);
      final thirty = Uint8List.fromList(List.generate(32, (i) => i));
      expect(decodeCallId(encodeCallId(thirty)), thirty);
    });

    test('malformed call ids are refused, never decoded into a key', () {
      expect(decodeCallId(encodeCallId(Uint8List(15))), isNull);
      expect(decodeCallId(encodeCallId(Uint8List(33))), isNull);
      expect(decodeCallId(''), isNull);
      expect(decodeCallId(null), isNull);
      expect(decodeCallId(42), isNull);
      expect(decodeCallId('not base64 !!'), isNull);
      expect(decodeCallId('A' * 65), isNull);
    });
  });

  group('call keys over the MLS group', () {
    late YapCore core;
    final gid = Uint8List.fromList(List.generate(16, (i) => i + 1));
    final callId = Uint8List.fromList(List.generate(16, (i) => 200 + i));

    setUpAll(() async {
      core = YapCore(await openBackend());
    });

    test('three members derive the same key for an epoch; another call id gives another key', () {
      final alice = core.deviceNew('alice/phone');
      final bob = core.deviceNew('bob/web');
      final carol = core.deviceNew('carol/laptop');
      core.convCreate(alice, gid);
      final addBob = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
      core.convJoin(bob, addBob.welcome);
      final addCarol = core.convAddMembers(alice, gid, [core.keyPackage(carol)]);
      core.convApplyCommit(bob, gid, addCarol.commit);
      core.convJoin(carol, addCarol.welcome);

      final a = deriveCallKey(core, alice, gid, callId);
      final b = deriveCallKey(core, bob, gid, callId);
      final c = deriveCallKey(core, carol, gid, callId);
      expect(a, b);
      expect(a, c);
      expect(a.length, callKeyLength);

      final otherCall = deriveCallKey(core, alice, gid, Uint8List.fromList(List.generate(16, (i) => i)));
      expect(otherCall, isNot(a));
    });

    test('a removed member derives nothing for the next epoch, and the remaining members get a new key', () {
      final alice = core.deviceNew('alice/phone');
      final bob = core.deviceNew('bob/web');
      final carol = core.deviceNew('carol/laptop');
      final gid2 = Uint8List.fromList(List.generate(16, (i) => i + 50));
      core.convCreate(alice, gid2);
      final addBob = core.convAddMembers(alice, gid2, [core.keyPackage(bob)]);
      core.convJoin(bob, addBob.welcome);
      final addCarol = core.convAddMembers(alice, gid2, [core.keyPackage(carol)]);
      core.convApplyCommit(bob, gid2, addCarol.commit);
      core.convJoin(carol, addCarol.welcome);
      final before = deriveCallKey(core, carol, gid2, callId);

      // Alice removes carol (a staged commit, confirmed, then applied by the others).
      final removal = core.convRemoveMembersStaged(alice, gid2, ['carol/']);
      core.convCommitConfirm(alice, gid2);
      core.convApplyCommit(bob, gid2, removal);
      core.convApplyCommit(carol, gid2, removal);

      expect(core.convIsActive(carol, gid2), isFalse);
      expect(core.convIsActive(bob, gid2), isTrue);
      final afterAlice = deriveCallKey(core, alice, gid2, callId);
      expect(deriveCallKey(core, bob, gid2, callId), afterAlice);
      expect(afterAlice, isNot(before), reason: 'the epoch changed, so the key did');
      expect(
        () => deriveCallKey(core, carol, gid2, callId),
        throwsA(isA<CoreException>()),
        reason: 'a removed device must not be able to export the new epoch secret',
      );
    });
  });
}
