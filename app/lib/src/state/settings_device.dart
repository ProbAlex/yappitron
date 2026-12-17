// Settings that belong to this device only, and are never synced: the app lock (a PIN with a
// throttle, and when it applies), hiding the app in the app switcher, and screen-capture
// protection on Android.
//
// The PIN is NOT encryption. It keeps a casual person who picks up an unlocked device out of the
// chats. Its hash is Argon2id (memory-hard, see `KDF_SLOW` in docs/CORE_API.md) over the PIN and a
// random salt, so guessing PINs offline from this device's storage costs real time per guess.
// Hashes made before that (HKDF, no version tag) still open the lock and are upgraded at the next
// correct unlock. docs/THREAT_MODEL.md says so.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/local_store.dart';

/// How long the app may be in the background before it asks for the PIN again.
enum LockTimeout {
  immediately(Duration.zero),
  oneMinute(Duration(minutes: 1)),
  fiveMinutes(Duration(minutes: 5)),
  fifteenMinutes(Duration(minutes: 15));

  const LockTimeout(this.after);
  final Duration after;
}

/// The wait before the next PIN guess is accepted after [failures] wrong guesses in a row: none
/// for the first four, then 30 seconds, doubling each time, never more than an hour.
Duration pinDelayAfter(int failures) {
  if (failures < 5) return Duration.zero;
  final doublings = failures - 5 > 10 ? 10 : failures - 5;
  final seconds = 30 * (1 << doublings);
  return Duration(seconds: seconds > 3600 ? 3600 : seconds);
}

/// Compare two byte strings without stopping at the first difference.
bool constantTimeEquals(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

enum PinResult { correct, wrong, waiting }

class PinCheck {
  const PinCheck(this.result, this.wait);
  final PinResult result;

  /// For [PinResult.wrong]: how long the next guess must wait. For [PinResult.waiting]: how much
  /// of the wait is left.
  final Duration wait;
}

/// A 4 to 12 digit PIN: a random salt and a hash, compared in constant time, with exponential
/// delays after wrong guesses. The delays are stored, so restarting the app does not reset them.
class PinGuard {
  PinGuard({required this.store, required this.derive, required this.slowDerive, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final LocalStore store;

  /// The old fast derivation (HKDF, `YapCore.deriveKey`). Only used to check hashes made before
  /// the slow one existed.
  final Uint8List Function(Uint8List secret, String label) derive;

  /// The memory-hard derivation (`YapCore.kdfSlow`): secret, salt. Used for every new hash.
  final Uint8List Function(Uint8List secret, Uint8List salt) slowDerive;
  final DateTime Function() _clock;

  static const hashLabel = 'yappitron applock v1';

  /// Stored with the hash when it was made by [slowDerive]. Missing means the old HKDF hash.
  static const kdfTag = 'argon2id-19m-2';
  static const _kdfKey = 'lock.kdf';
  static final _pinFormat = RegExp(r'^\d{4,12}$');

  static bool isValidPin(String pin) => _pinFormat.hasMatch(pin);

  Future<bool> get isSet async => await store.getString('lock.hash') != null;

  Uint8List _hashSlow(String pin, Uint8List salt) => slowDerive(Uint8List.fromList(utf8.encode(pin)), salt);

  Uint8List _hashLegacy(String pin, Uint8List salt) =>
      derive(Uint8List.fromList([...utf8.encode(pin), ...salt]), hashLabel);

  /// Store a new salt and a slow hash of [pin].
  Future<void> _storeHash(String pin) async {
    final salt = randomBytes(16);
    await store.putString('lock.salt', base64Encode(salt));
    await store.putString('lock.hash', base64Encode(_hashSlow(pin, salt)));
    await store.putString(_kdfKey, kdfTag);
  }

  Future<void> setPin(String pin) async {
    if (!isValidPin(pin)) throw ArgumentError('A PIN is 4 to 12 digits.');
    await _storeHash(pin);
    await _resetThrottle();
  }

  Future<void> clear() async {
    for (final k in ['lock.salt', 'lock.hash', _kdfKey, 'lock.fails', 'lock.until']) {
      await store.delete(k);
    }
  }

  /// How long a guess must still wait (zero when one may be made now).
  Future<Duration> waiting() async {
    final until = int.tryParse(await store.getString('lock.until') ?? '') ?? 0;
    final left = until - _clock().millisecondsSinceEpoch;
    return left <= 0 ? Duration.zero : Duration(milliseconds: left);
  }

  /// Check [pin]. A guess made during a wait is refused without being checked.
  Future<PinCheck> enter(String pin) async {
    final wait = await waiting();
    if (wait > Duration.zero) return PinCheck(PinResult.waiting, wait);
    final salt = base64Decode(await store.getString('lock.salt') ?? '');
    final expected = base64Decode(await store.getString('lock.hash') ?? '');
    if (salt.isEmpty || expected.isEmpty) throw StateError('No PIN is set.');
    final legacy = await store.getString(_kdfKey) != kdfTag;
    final computed = isValidPin(pin) ? (legacy ? _hashLegacy(pin, salt) : _hashSlow(pin, salt)) : null;
    if (computed != null && constantTimeEquals(computed, expected)) {
      // An old fast hash is replaced by the slow one, under a fresh salt, now that the PIN is known.
      if (legacy) await _storeHash(pin);
      await _resetThrottle();
      return const PinCheck(PinResult.correct, Duration.zero);
    }
    final failures = (int.tryParse(await store.getString('lock.fails') ?? '') ?? 0) + 1;
    final delay = pinDelayAfter(failures);
    await store.putString('lock.fails', '$failures');
    await store.putString('lock.until', '${_clock().millisecondsSinceEpoch + delay.inMilliseconds}');
    return PinCheck(PinResult.wrong, delay);
  }

  Future<void> _resetThrottle() async {
    await store.delete('lock.fails');
    await store.delete('lock.until');
  }
}

const _windowChannel = MethodChannel('yappitron/window');

/// Android only: FLAG_SECURE (no screenshots, no screen recording, blank in the app switcher).
/// Other platforms have no such switch, so this does nothing there.
Future<void> applyScreenPrivacy(bool on) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await _windowChannel.invokeMethod<void>('setSecure', {'enabled': on});
  } catch (_) {
    // Best effort: no native side in this build (an older binary, or a test without the Flutter
    // binding), or the window could not be changed. The setting still shows what was chosen.
  }
}

/// The device-local settings. Load once at start ([load]); changes are saved at once.
class DeviceSettings extends ChangeNotifier {
  DeviceSettings({
    required LocalStore store,
    required Uint8List Function(Uint8List, String) derive,
    required Uint8List Function(Uint8List, Uint8List) kdfSlow,
  }) : _store = store,
       pinGuard = PinGuard(store: store, derive: derive, slowDerive: kdfSlow);

  final LocalStore _store;
  final PinGuard pinGuard;

  static const _kTimeout = 'device.lockTimeout';
  static const _kHide = 'device.hideSwitcher';
  static const _kNoCapture = 'device.noCapture';

  /// Whether a PIN is set (cached, so the lock can be drawn without waiting for storage).
  bool hasPin = false;
  LockTimeout lockTimeout = LockTimeout.immediately;
  bool hideInSwitcher = true;
  bool blockScreenshots = false;

  Future<void> load() async {
    hasPin = await pinGuard.isSet;
    final t = await _store.getString(_kTimeout);
    lockTimeout = LockTimeout.values.where((e) => e.name == t).firstOrNull ?? LockTimeout.immediately;
    hideInSwitcher = (await _store.getString(_kHide)) != '0';
    blockScreenshots = (await _store.getString(_kNoCapture)) == '1';
    notifyListeners();
    // Only when on: the window is plain by default, and no platform call is needed for that.
    if (blockScreenshots) await applyScreenPrivacy(true);
  }

  Future<void> setLockTimeout(LockTimeout v) async {
    lockTimeout = v;
    notifyListeners();
    await _store.putString(_kTimeout, v.name);
  }

  Future<void> setHideInSwitcher(bool v) async {
    hideInSwitcher = v;
    notifyListeners();
    await _store.putString(_kHide, v ? '1' : '0');
  }

  Future<void> setBlockScreenshots(bool v) async {
    blockScreenshots = v;
    notifyListeners();
    await _store.putString(_kNoCapture, v ? '1' : '0');
    await applyScreenPrivacy(v);
  }

  /// Set or replace the PIN.
  Future<void> setPin(String pin) async {
    await pinGuard.setPin(pin);
    hasPin = true;
    notifyListeners();
  }

  Future<void> removePin() async {
    await pinGuard.clear();
    hasPin = false;
    notifyListeners();
  }
}
