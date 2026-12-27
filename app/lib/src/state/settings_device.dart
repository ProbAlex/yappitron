// Settings that belong to this device only, and are never synced: the app lock (a PIN with a
// throttle, and when it applies), hiding the app in the app switcher, screen-capture protection
// on Android, terms acceptance, per-account push opt-in, and the automatic download rules.
//
// The PIN is NOT encryption. It keeps a casual person who picks up an unlocked device out of the
// chats. Its hash is Argon2id (memory-hard, see `KDF_SLOW` in docs/CORE_API.md) over the PIN and a
// random salt, so guessing PINs offline from this device's storage costs real time per guess.
// Hashes made before that (HKDF, no version tag) still open the lock and are upgraded at the next
// correct unlock. docs/THREAT_MODEL.md says so.

import 'dart:async';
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

  /// The memory-hard derivation (`YapCore.kdfSlow` / `YapCore.kdfSlowAsync`): secret, salt.
  /// Used for every new hash.
  final FutureOr<Uint8List> Function(Uint8List secret, Uint8List salt) slowDerive;
  final DateTime Function() _clock;

  static const hashLabel = 'yappitron applock v1';

  /// Stored with the hash when it was made by [slowDerive]. Missing means the old HKDF hash.
  static const kdfTag = 'argon2id-19m-2';
  static const _kdfKey = 'lock.kdf';
  static final _pinFormat = RegExp(r'^\d{4,12}$');

  static bool isValidPin(String pin) => _pinFormat.hasMatch(pin);

  Future<bool> get isSet async => await store.getString('lock.hash') != null;

  Future<Uint8List> _hashSlow(String pin, Uint8List salt) async =>
      await slowDerive(Uint8List.fromList(utf8.encode(pin)), salt);

  Uint8List _hashLegacy(String pin, Uint8List salt) =>
      derive(Uint8List.fromList([...utf8.encode(pin), ...salt]), hashLabel);

  /// Store a new salt and a slow hash of [pin].
  Future<void> _storeHash(String pin) async {
    final salt = randomBytes(16);
    final hash = await _hashSlow(pin, salt);
    await store.putString('lock.salt', base64Encode(salt));
    await store.putString('lock.hash', base64Encode(hash));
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
    final computed = isValidPin(pin)
        ? (legacy ? _hashLegacy(pin, salt) : await _hashSlow(pin, salt))
        : null;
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

/// The device's automatic download rules (settings_device.dart holds the values).
class AutoLoadRules {
  const AutoLoadRules({this.images = true, this.videos = false, this.voice = true, this.filesMaxBytes = 10 * 1024 * 1024});

  /// Photos load by themselves up to [kAutoLoadImageBytes].
  final bool images;

  /// Videos load by themselves (they are never played by themselves).
  final bool videos;

  final bool voice;

  /// Other files load by themselves up to this size; 0 means never.
  final int filesMaxBytes;
}

/// Largest photo that loads by itself (the setting is on); bigger ones wait for a tap.
const kAutoLoadImageBytes = 25 * 1024 * 1024;

/// The device-local settings. Load once at start ([load]); changes are saved at once.
class DeviceSettings extends ChangeNotifier {
  DeviceSettings({
    required LocalStore store,
    required Uint8List Function(Uint8List, String) derive,
    required FutureOr<Uint8List> Function(Uint8List, Uint8List) kdfSlow,
  }) : _store = store,
       pinGuard = PinGuard(store: store, derive: derive, slowDerive: kdfSlow);

  final LocalStore _store;
  final PinGuard pinGuard;

  static const _kTimeout = 'device.lockTimeout';
  static const _kHide = 'device.hideSwitcher';
  static const _kNoCapture = 'device.noCapture';
  static const _kDlImages = 'device.dlImages';
  static const _kDlVideos = 'device.dlVideos';
  static const _kDlVoice = 'device.dlVoice';
  static const _kDlFilesMb = 'device.dlFilesMb';
  static const _kDlImported = 'device.dlImported';
  static const _kPush = 'device.push';
  static const _kPushPromptDismissed = 'device.pushPromptDismissed';
  static const _kPushOptedOut = 'device.pushOptedOut';
  static const _kTerms = 'device.termsAccepted';

  /// Current version of Terms of Service & Privacy Policy required before sign-up/sign-in.
  static const currentTermsVersion = '2026-12-v1';

  String? _activeUser;
  String get _pushKey => _activeUser == null ? _kPush : '$_kPush.$_activeUser';
  String get _pushPromptDismissedKey =>
      _activeUser == null ? _kPushPromptDismissed : '$_kPushPromptDismissed.$_activeUser';
  String get _pushOptedOutKey =>
      _activeUser == null ? _kPushOptedOut : '$_kPushOptedOut.$_activeUser';

  /// Whether a PIN is set (cached, so the lock can be drawn without waiting for storage).
  bool hasPin = false;
  LockTimeout lockTimeout = LockTimeout.immediately;
  bool hideInSwitcher = true;
  bool blockScreenshots = false;

  /// Push notifications are on for this device for the active account. Scoped per username so
  /// switching accounts on the same device never leaks push opt-in.
  bool pushOnHere = false;

  /// True once the user dismissed or acted on the home notifications prompt for this account.
  bool pushPromptDismissed = false;

  /// True when the user explicitly disabled push notifications for this account on this device.
  bool pushOptedOut = false;

  /// The persisted Terms version the person accepted on this device, or null if not yet accepted.
  String? termsAcceptedVersion;

  /// True once the person has accepted [currentTermsVersion].
  bool get termsAccepted => termsAcceptedVersion == currentTermsVersion;

  /// Photos load by themselves (up to [kAutoLoadImageBytes]).
  bool autoDownloadImages = true;

  /// Videos load by themselves. They are never played by themselves.
  bool autoDownloadVideos = false;

  bool autoDownloadVoice = true;

  /// Other files (and text and Markdown previews) load by themselves up to this size; 0 = never.
  int autoDownloadFilesMaxMb = 10;

  /// The rules the media widgets use.
  AutoLoadRules get autoLoadRules => AutoLoadRules(
    images: autoDownloadImages,
    videos: autoDownloadVideos,
    voice: autoDownloadVoice,
    filesMaxBytes: autoDownloadFilesMaxMb * 1024 * 1024,
  );

  Future<void> load() async {
    hasPin = await pinGuard.isSet;
    final t = await _store.getString(_kTimeout);
    lockTimeout = LockTimeout.values.where((e) => e.name == t).firstOrNull ?? LockTimeout.immediately;
    hideInSwitcher = (await _store.getString(_kHide)) != '0';
    blockScreenshots = (await _store.getString(_kNoCapture)) == '1';
    pushOnHere = (await _store.getString(_pushKey)) == '1';
    pushPromptDismissed = (await _store.getString(_pushPromptDismissedKey)) == '1';
    pushOptedOut = (await _store.getString(_pushOptedOutKey)) == '1';
    termsAcceptedVersion = await _store.getString(_kTerms);
    autoDownloadImages = (await _store.getString(_kDlImages)) != '0';
    autoDownloadVideos = (await _store.getString(_kDlVideos)) == '1';
    autoDownloadVoice = (await _store.getString(_kDlVoice)) != '0';
    autoDownloadFilesMaxMb = int.tryParse(await _store.getString(_kDlFilesMb) ?? '') ?? 10;
    notifyListeners();
    // Only when on: the window is plain by default, and no platform call is needed for that.
    if (blockScreenshots) await applyScreenPrivacy(true);
  }

  /// Bind per-account device preferences (push opt-in) to [username], migrating once from the
  /// legacy unscoped `device.push` key if present. Pass null on sign-out.
  Future<void> setActiveUser(String? username) async {
    _activeUser = username;
    if (username == null) {
      if (pushOnHere || pushPromptDismissed || pushOptedOut) {
        pushOnHere = false;
        pushPromptDismissed = false;
        pushOptedOut = false;
        notifyListeners();
      }
      return;
    }
    final scopedKey = '$_kPush.$username';
    var val = await _store.getString(scopedKey);
    if (val == null) {
      final legacy = await _store.getString(_kPush);
      if (legacy != null) {
        val = legacy;
        await _store.putString(scopedKey, legacy);
        await _store.delete(_kPush);
      }
    }
    pushOnHere = val == '1';
    pushPromptDismissed = (await _store.getString('$_kPushPromptDismissed.$username')) == '1';
    pushOptedOut = (await _store.getString('$_kPushOptedOut.$username')) == '1';
    notifyListeners();
  }

  Future<void> clearPushForUser(String username) async {
    await _store.delete('$_kPush.$username');
    await _store.delete('$_kPushPromptDismissed.$username');
    await _store.delete('$_kPushOptedOut.$username');
    if (_activeUser == username) {
      pushOnHere = false;
      pushPromptDismissed = false;
      pushOptedOut = false;
      notifyListeners();
    }
  }

  Future<void> acceptTerms([String version = currentTermsVersion]) async {
    termsAcceptedVersion = version;
    notifyListeners();
    await _store.putString(_kTerms, version);
  }

  Future<void> setPushOnHere(bool on) async {
    pushOnHere = on;
    notifyListeners();
    await _store.putString(_pushKey, on ? '1' : '0');
  }

  Future<void> setPushPromptDismissed(bool dismissed) async {
    pushPromptDismissed = dismissed;
    notifyListeners();
    await _store.putString(_pushPromptDismissedKey, dismissed ? '1' : '0');
  }

  Future<void> setPushOptedOut(bool optedOut) async {
    pushOptedOut = optedOut;
    notifyListeners();
    await _store.putString(_pushOptedOutKey, optedOut ? '1' : '0');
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

  Future<void> setAutoDownloadImages(bool v) async {
    autoDownloadImages = v;
    notifyListeners();
    await _store.putString(_kDlImages, v ? '1' : '0');
  }

  Future<void> setAutoDownloadVideos(bool v) async {
    autoDownloadVideos = v;
    notifyListeners();
    await _store.putString(_kDlVideos, v ? '1' : '0');
  }

  Future<void> setAutoDownloadVoice(bool v) async {
    autoDownloadVoice = v;
    notifyListeners();
    await _store.putString(_kDlVoice, v ? '1' : '0');
  }

  /// [mb] is 0 for never, else the largest size (in MB) that loads by itself.
  Future<void> setAutoDownloadFilesMaxMb(int mb) async {
    autoDownloadFilesMaxMb = mb;
    notifyListeners();
    await _store.putString(_kDlFilesMb, '$mb');
  }

  /// Once per device: the rules the synced settings held before they moved here. A value already
  /// chosen on this device is kept.
  Future<void> importLegacyAutoLoad({bool? images, bool? videos, int? filesMb}) async {
    if (await _store.getString(_kDlImported) == '1') return;
    if (images != null && await _store.getString(_kDlImages) == null) {
      await setAutoDownloadImages(images);
    }
    if (videos != null && await _store.getString(_kDlVideos) == null) {
      await setAutoDownloadVideos(videos);
    }
    if (filesMb != null && await _store.getString(_kDlFilesMb) == null) {
      await setAutoDownloadFilesMaxMb(filesMb);
    }
    await _store.putString(_kDlImported, '1');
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
