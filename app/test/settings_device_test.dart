// The PIN guard and the device-local settings. Uses a fake key derivation and clock, so the
// throttle and the comparison can be checked exactly. No core needed.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/settings_device.dart';

/// A stand-in for the core's derivation: deterministic, and different for each label and input.
Uint8List fakeDerive(Uint8List secret, String label) {
  final out = Uint8List(32);
  final bytes = [...utf8.encode(label), ...secret];
  for (var i = 0; i < bytes.length; i++) {
    out[i % 32] = (out[i % 32] * 31 + bytes[i] + i) & 0xff;
  }
  return out;
}

/// A stand-in for the slow derivation: a different function from [fakeDerive], so a hash made
/// by one can never be mistaken for the other.
Uint8List fakeSlow(Uint8List secret, Uint8List salt) =>
    fakeDerive(Uint8List.fromList([...secret, 0xff, ...salt]), 'slow');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pinDelayAfter', () {
    test('the first four wrong guesses have no delay', () {
      for (var n = 0; n < 5; n++) {
        expect(pinDelayAfter(n), Duration.zero, reason: 'after $n');
      }
    });

    test('from the fifth wrong guess the delay doubles from 30 seconds', () {
      expect(pinDelayAfter(5), const Duration(seconds: 30));
      expect(pinDelayAfter(6), const Duration(seconds: 60));
      expect(pinDelayAfter(7), const Duration(seconds: 120));
      expect(pinDelayAfter(8), const Duration(seconds: 240));
    });

    test('the delay never exceeds an hour, and huge counts do not overflow', () {
      expect(pinDelayAfter(20), const Duration(hours: 1));
      expect(pinDelayAfter(10000), const Duration(hours: 1));
    });
  });

  group('constantTimeEquals', () {
    test('equal bytes are equal, anything else is not', () {
      expect(constantTimeEquals(Uint8List.fromList([1, 2, 3]), Uint8List.fromList([1, 2, 3])), isTrue);
      expect(constantTimeEquals(Uint8List.fromList([1, 2, 3]), Uint8List.fromList([1, 2, 4])), isFalse);
      expect(constantTimeEquals(Uint8List.fromList([1, 2]), Uint8List.fromList([1, 2, 3])), isFalse);
      expect(constantTimeEquals(Uint8List(0), Uint8List(0)), isTrue);
    });
  });

  group('PinGuard', () {
    late MemoryStore store;
    late DateTime now;
    late PinGuard guard;

    setUp(() {
      store = MemoryStore();
      now = DateTime(2026, 1, 1, 12);
      guard = PinGuard(store: store, derive: fakeDerive, slowDerive: fakeSlow, clock: () => now);
    });

    test('only 4 to 12 digits are PINs', () {
      expect(PinGuard.isValidPin('1234'), isTrue);
      expect(PinGuard.isValidPin('123456789012'), isTrue);
      expect(PinGuard.isValidPin('123'), isFalse);
      expect(PinGuard.isValidPin('1234567890123'), isFalse);
      expect(PinGuard.isValidPin('12a4'), isFalse);
      expect(PinGuard.isValidPin(''), isFalse);
    });

    test('setting a PIN refuses a bad one', () async {
      expect(() => guard.setPin('12'), throwsArgumentError);
      expect(await guard.isSet, isFalse);
    });

    test('the right PIN opens, a wrong one does not', () async {
      await guard.setPin('2468');
      expect(await guard.isSet, isTrue);
      expect((await guard.enter('2468')).result, PinResult.correct);
      expect((await guard.enter('2469')).result, PinResult.wrong);
    });

    test('the stored value is a salted hash, never the PIN', () async {
      await guard.setPin('2468');
      final raw = [await store.getString('lock.hash'), await store.getString('lock.salt')].join();
      expect(raw.contains('2468'), isFalse);
      expect(base64Decode(await store.getString('lock.hash') ?? '').length, 32);
    });

    test('a new hash is marked as the slow kind, and a PIN is never stored in plain form', () async {
      await guard.setPin('2468');
      expect(await store.getString('lock.kdf'), PinGuard.kdfTag);
      final salt = base64Decode(await store.getString('lock.salt') ?? '');
      expect(
        base64Decode(await store.getString('lock.hash') ?? ''),
        fakeSlow(Uint8List.fromList(utf8.encode('2468')), salt),
      );
    });

    test('an old fast hash still opens the lock, and is upgraded to the slow one', () async {
      // A hash written by the previous build: HKDF over PIN and salt, no version tag.
      final salt = randomBytes(16);
      await store.putString('lock.salt', base64Encode(salt));
      await store.putString(
        'lock.hash',
        base64Encode(fakeDerive(Uint8List.fromList([...utf8.encode('2468'), ...salt]), PinGuard.hashLabel)),
      );
      expect(await store.getString('lock.kdf'), isNull);

      expect((await guard.enter('2469')).result, PinResult.wrong);
      expect((await guard.enter('2468')).result, PinResult.correct);
      expect(await store.getString('lock.kdf'), PinGuard.kdfTag, reason: 'upgraded on the successful unlock');

      final upgradedSalt = base64Decode(await store.getString('lock.salt') ?? '');
      expect(upgradedSalt, isNot(salt));
      final again = PinGuard(store: store, derive: fakeDerive, slowDerive: fakeSlow, clock: () => now);
      expect((await again.enter('2468')).result, PinResult.correct, reason: 'the upgraded hash verifies');
      expect((await again.enter('2460')).result, PinResult.wrong);
    });

    test('a wrong PIN never upgrades an old hash', () async {
      final salt = randomBytes(16);
      await store.putString('lock.salt', base64Encode(salt));
      await store.putString(
        'lock.hash',
        base64Encode(fakeDerive(Uint8List.fromList([...utf8.encode('2468'), ...salt]), PinGuard.hashLabel)),
      );
      await guard.enter('0000');
      expect(await store.getString('lock.kdf'), isNull);
      expect(await store.getString('lock.salt'), base64Encode(salt));
    });

    test('two PINs with the same digits in different salts give different hashes', () async {
      await guard.setPin('2468');
      final first = await store.getString('lock.hash');
      await guard.setPin('2468');
      expect(await store.getString('lock.hash'), isNot(first));
    });

    test('wrong guesses wait longer and longer, and a wait refuses even the right PIN', () async {
      await guard.setPin('2468');
      for (var i = 0; i < 4; i++) {
        expect((await guard.enter('0000')).wait, Duration.zero);
      }
      final fifth = await guard.enter('0000');
      expect(fifth.result, PinResult.wrong);
      expect(fifth.wait, const Duration(seconds: 30));

      final during = await guard.enter('2468');
      expect(during.result, PinResult.waiting, reason: 'the right PIN is not checked during a wait');
      expect(during.wait, const Duration(seconds: 30));

      now = now.add(const Duration(seconds: 31));
      expect((await guard.enter('2468')).result, PinResult.correct);
    });

    test('the throttle survives a restart (a new guard on the same store)', () async {
      await guard.setPin('2468');
      for (var i = 0; i < 5; i++) {
        await guard.enter('0000');
      }
      final restarted = PinGuard(store: store, derive: fakeDerive, slowDerive: fakeSlow, clock: () => now);
      expect(await restarted.waiting(), const Duration(seconds: 30));
      expect((await restarted.enter('2468')).result, PinResult.waiting);
    });

    test('a correct PIN resets the count', () async {
      await guard.setPin('2468');
      for (var i = 0; i < 4; i++) {
        await guard.enter('0000');
      }
      expect((await guard.enter('2468')).result, PinResult.correct);
      for (var i = 0; i < 4; i++) {
        expect((await guard.enter('0000')).wait, Duration.zero);
      }
    });

    test('clear removes the PIN and its throttle', () async {
      await guard.setPin('2468');
      for (var i = 0; i < 5; i++) {
        await guard.enter('0000');
      }
      await guard.clear();
      expect(await guard.isSet, isFalse);
      expect(await store.getString('lock.until'), isNull);
    });
  });

  group('DeviceSettings', () {
    test('defaults, then changes survive a reload', () async {
      final store = MemoryStore();
      final d = DeviceSettings(store: store, derive: fakeDerive, kdfSlow: fakeSlow);
      await d.load();
      expect(d.hasPin, isFalse);
      expect(d.lockTimeout, LockTimeout.immediately);
      expect(d.hideInSwitcher, isTrue);
      expect(d.blockScreenshots, isFalse);

      await d.setLockTimeout(LockTimeout.fiveMinutes);
      await d.setHideInSwitcher(false);
      await d.setBlockScreenshots(true);
      await d.setPin('1357');

      final again = DeviceSettings(store: store, derive: fakeDerive, kdfSlow: fakeSlow);
      await again.load();
      expect(again.lockTimeout, LockTimeout.fiveMinutes);
      expect(again.hideInSwitcher, isFalse);
      expect(again.blockScreenshots, isTrue);
      expect(again.hasPin, isTrue);
    });

    test('an unknown stored timeout falls back to immediately', () async {
      final store = MemoryStore();
      await store.putString('device.lockTimeout', 'forever');
      final d = DeviceSettings(store: store, derive: fakeDerive, kdfSlow: fakeSlow);
      await d.load();
      expect(d.lockTimeout, LockTimeout.immediately);
    });

    test('the timeout durations', () {
      expect(LockTimeout.immediately.after, Duration.zero);
      expect(LockTimeout.oneMinute.after, const Duration(minutes: 1));
      expect(LockTimeout.fiveMinutes.after, const Duration(minutes: 5));
      expect(LockTimeout.fifteenMinutes.after, const Duration(minutes: 15));
    });
  });
}
