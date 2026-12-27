// Native storage (iOS, Android, macOS, Linux, Windows):
// - Small settings strings live in SharedPreferences.
// - Sealed binary blobs (MLS device state, conversations, messages, settings) live as raw files
//   inside `<ApplicationSupportDirectory>/yap_vault/` with atomic writes, avoiding iOS
//   NSUserDefaults 4 MB bloat and Android SharedPreferences full-XML rewrites.
// - Legacy base64 entries in SharedPreferences are transparently migrated into `yap_vault/` on
//   first read and removed from SharedPreferences.
// - On iOS, a dual Keychain + SharedPreferences install marker distinguishes fresh installs and
//   uninstall+reinstalls from upgrades and ordinary relaunches so existing keys are never wiped.
// - FlutterSecureStorage reads/writes never call deleteAll() on per-key errors; only confirmed
//   permanent single-key cryptographic invalidation removes that single key.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_store_base.dart';

/// Keychain-resident install identifier on iOS (survives uninstall/reinstall).
@visibleForTesting
const iosKeychainInstallMarkerKey = 'yap.install.id';

/// SharedPreferences-resident install identifier on iOS (cleared on uninstall).
@visibleForTesting
const iosPrefsInstallMarkerKey = 'yap.prefs_install_id';

const _priorUserDataPrefixes = <String>[
  'convs.',
  'device.',
  'msgs.',
  'session.',
  'settings.',
  'hist.',
  'lock.',
];

const _permanentCryptoErrorMarkers = <String>[
  'badpaddingexception',
  'aeadbadtagexception',
  'invalidkeyexception',
  'keypermanentlyinvalidatedexception',
  'javax.crypto',
  'signatureexception',
];

/// Minimal secure key-value interface so [PlatformStore] and iOS Keychain reconciliation can be
/// tested deterministically without platform channels.
@visibleForTesting
abstract interface class SecureKeyValueStore {
  Future<String?> read({required String key});
  Future<void> write({required String key, required String value});
  Future<void> delete({required String key});
  Future<void> deleteAll();
}

class _FlutterSecureStorageAdapter implements SecureKeyValueStore {
  const _FlutterSecureStorageAdapter(this._inner);
  final FlutterSecureStorage _inner;

  @override
  Future<String?> read({required String key}) => _inner.read(key: key);

  @override
  Future<void> write({required String key, required String value}) =>
      _inner.write(key: key, value: value);

  @override
  Future<void> delete({required String key}) => _inner.delete(key: key);

  @override
  Future<void> deleteAll() => _inner.deleteAll();
}

/// Decision made on iOS boot to reconcile Keychain vs installation-local state.
@visibleForTesting
enum IosKeychainInstallAction {
  /// Matching markers in Keychain and SharedPreferences: ordinary relaunch.
  keepExisting,

  /// Existing vault/preference data detected while one or both markers are missing:
  /// upgrade from a pre-marker build. Never wipe Keychain; write one fresh matching id to both.
  migrateUpgrade,

  /// SharedPreferences marker exists while Keychain marker is missing (e.g. restored backup):
  /// never wipe Keychain; write the existing prefs marker back into Keychain to re-link.
  relinkKeychainFromPrefs,

  /// Leftover Keychain marker with no SharedPreferences marker and no prior user data:
  /// uninstall + reinstall. Clear orphaned Keychain entries once and write fresh matching ids.
  clearReinstall,

  /// Neither marker nor prior user data exists: brand-new install.
  /// Clear any stray Keychain entries once and write fresh matching ids.
  clearFreshInstall,
}

String _newInstallId() => base64Url.encode(randomBytes(16)).replaceAll('=', '');

/// Pure decision function for iOS Keychain startup reconciliation.
@visibleForTesting
IosKeychainInstallAction decideIosKeychainInstallAction({
  required String? keychainMarker,
  required String? prefsMarker,
  required bool hasPriorUserData,
}) {
  final k = (keychainMarker != null && keychainMarker.isNotEmpty) ? keychainMarker : null;
  final p = (prefsMarker != null && prefsMarker.isNotEmpty) ? prefsMarker : null;

  if (p != null && p == k) {
    return IosKeychainInstallAction.keepExisting;
  }
  if (k == null && p != null) {
    return IosKeychainInstallAction.relinkKeychainFromPrefs;
  }
  if ((p == null || k == null) && hasPriorUserData) {
    return IosKeychainInstallAction.migrateUpgrade;
  }
  if (k != null && p == null && !hasPriorUserData) {
    return IosKeychainInstallAction.clearReinstall;
  }
  if (k == null && p == null && !hasPriorUserData) {
    return IosKeychainInstallAction.clearFreshInstall;
  }
  // Both markers exist with different values (e.g. restored prefs on an existing device):
  // preserve existing keys and re-sync both markers without calling deleteAll().
  return IosKeychainInstallAction.migrateUpgrade;
}

/// Returns true if prior user vault data exists in SharedPreferences or `<support>/yap_vault/`.
@visibleForTesting
Future<bool> hasPriorUserData({
  required SharedPreferences prefs,
  required Directory vaultDir,
}) async {
  for (final key in prefs.getKeys()) {
    for (final prefix in _priorUserDataPrefixes) {
      if (key.startsWith(prefix)) return true;
    }
  }
  try {
    if (await vaultDir.exists()) {
      await for (final entity in vaultDir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.bin')) {
          return true;
        }
      }
    }
  } on FileSystemException {
    // Fail safe toward preserving Keychain keys if the vault directory cannot be enumerated.
    return true;
  }
  return false;
}

/// Runs the upgrade-safe and reinstall-safe iOS Keychain marker reconciliation.
/// Returns `null` if reading the Keychain marker fails (fail-closed: never deletes on error).
@visibleForTesting
Future<IosKeychainInstallAction?> reconcileIosKeychainInstall({
  required SharedPreferences prefs,
  required Directory vaultDir,
  required SecureKeyValueStore secure,
  String Function()? generateId,
}) async {
  final String? keychainMarker;
  try {
    keychainMarker = await secure.read(key: iosKeychainInstallMarkerKey);
  } catch (_) {
    return null;
  }
  final prefsMarker = prefs.getString(iosPrefsInstallMarkerKey);
  final priorData = await hasPriorUserData(prefs: prefs, vaultDir: vaultDir);
  final action = decideIosKeychainInstallAction(
    keychainMarker: keychainMarker,
    prefsMarker: prefsMarker,
    hasPriorUserData: priorData,
  );
  switch (action) {
    case IosKeychainInstallAction.keepExisting:
      return action;
    case IosKeychainInstallAction.relinkKeychainFromPrefs:
      final marker = prefsMarker!;
      try {
        await secure.write(key: iosKeychainInstallMarkerKey, value: marker);
      } catch (_) {}
      return action;
    case IosKeychainInstallAction.migrateUpgrade:
      final id = (generateId ?? _newInstallId)();
      try {
        await secure.write(key: iosKeychainInstallMarkerKey, value: id);
        await prefs.setString(iosPrefsInstallMarkerKey, id);
      } catch (_) {}
      return action;
    case IosKeychainInstallAction.clearReinstall:
    case IosKeychainInstallAction.clearFreshInstall:
      try {
        await secure.deleteAll();
      } catch (_) {}
      final id = (generateId ?? _newInstallId)();
      try {
        await secure.write(key: iosKeychainInstallMarkerKey, value: id);
        await prefs.setString(iosPrefsInstallMarkerKey, id);
      } catch (_) {}
      return action;
  }
}

/// Returns true only when [error] clearly indicates confirmed permanent cryptographic key
/// invalidation in platform secure storage (e.g. Android Keystore BadPaddingException after OS
/// backup restore), never for transient I/O, locked-device, or platform-channel errors.
@visibleForTesting
bool isPermanentSecureStorageKeyInvalidation(PlatformException error) {
  final haystack = '${error.code} ${error.message ?? ''} ${error.details ?? ''}'.toLowerCase();
  for (final marker in _permanentCryptoErrorMarkers) {
    if (haystack.contains(marker)) return true;
  }
  return false;
}

const _defaultSecureStorage = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);

class PlatformStore implements LocalStore {
  PlatformStore._(this._prefs, this._vaultDir, this._secure);

  /// Opens the platform store, reconciling iOS Keychain markers safely before creating
  /// `<ApplicationSupportDirectory>/yap_vault/`.
  static Future<PlatformStore> open() async {
    final prefs = await SharedPreferences.getInstance();
    const secureStore = _FlutterSecureStorageAdapter(_defaultSecureStorage);
    final supportDir = await getApplicationSupportDirectory();
    final vaultDir = Directory('${supportDir.path}${Platform.pathSeparator}yap_vault');
    if (Platform.isIOS) {
      await reconcileIosKeychainInstall(
        prefs: prefs,
        vaultDir: vaultDir,
        secure: secureStore,
      );
    }
    if (!await vaultDir.exists()) {
      await vaultDir.create(recursive: true);
    }
    return PlatformStore._(prefs, vaultDir, secureStore);
  }

  /// Tests only: construct a file-backed store against a temporary directory and optional
  /// injectable secure storage.
  @visibleForTesting
  factory PlatformStore.forTesting({
    required SharedPreferences prefs,
    required Directory vaultDir,
    FlutterSecureStorage secure = _defaultSecureStorage,
    SecureKeyValueStore? secureStore,
  }) => PlatformStore._(
    prefs,
    vaultDir,
    secureStore ?? _FlutterSecureStorageAdapter(secure),
  );

  final SharedPreferences _prefs;
  final Directory _vaultDir;
  final SecureKeyValueStore _secure;
  int _tmpCounter = 0;

  File _fileFor(String key) {
    // Base64url encoding is injective, ASCII-safe, and free of path separators or `..`.
    final encoded = base64Url.encode(utf8.encode(key)).replaceAll('=', '');
    return File('${_vaultDir.path}${Platform.pathSeparator}$encoded.bin');
  }

  Future<void> _writeAtomic(File target, Uint8List value) async {
    if (!await _vaultDir.exists()) {
      await _vaultDir.create(recursive: true);
    }
    final tmp = File('${target.path}.tmp.${pid}_${_tmpCounter++}');
    await tmp.writeAsBytes(value, flush: true);
    try {
      await tmp.rename(target.path);
    } catch (_) {
      // Windows rename over an existing file may fail if not removed first.
      if (await target.exists()) {
        try {
          await target.delete();
        } catch (_) {}
      }
      await tmp.rename(target.path);
    }
  }

  @override
  Future<String?> getString(String key) async => _prefs.getString(key);

  @override
  Future<void> putString(String key, String value) => _prefs.setString(key, value);

  @override
  Future<Uint8List?> getBytes(String key) async {
    final file = _fileFor(key);
    try {
      if (await file.exists()) {
        return await file.readAsBytes();
      }
    } on FileSystemException {
      // Fall through to legacy check if file could not be read.
    }
    final legacy = _prefs.getString(key);
    if (legacy == null) return null;
    final Uint8List bytes;
    try {
      bytes = base64.decode(legacy);
    } on FormatException {
      return null;
    }
    try {
      await _writeAtomic(file, bytes);
      await _prefs.remove(key);
    } on FileSystemException {
      // Keep returning the decoded bytes; migration will retry next time.
    }
    return bytes;
  }

  @override
  Future<void> putBytes(String key, Uint8List value) async {
    final file = _fileFor(key);
    await _writeAtomic(file, value);
    if (_prefs.containsKey(key)) {
      await _prefs.remove(key);
    }
  }

  @override
  Future<void> putBytesBatch(Map<String, Uint8List> entries) async {
    for (final entry in entries.entries) {
      await putBytes(entry.key, entry.value);
    }
  }

  @override
  Future<void> delete(String key) async {
    final file = _fileFor(key);
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Already gone.
    }
    await _prefs.remove(key);
  }

  Future<String?> _readSecure(String key) async {
    try {
      return await _secure.read(key: key);
    } on PlatformException catch (e) {
      if (!isPermanentSecureStorageKeyInvalidation(e)) rethrow;
      // Confirmed permanent cryptographic key invalidation (e.g. Android Keystore
      // BadPaddingException after OS backup restore): delete only this single corrupted key.
      try {
        await _secure.delete(key: key);
      } catch (_) {}
      return null;
    }
  }

  Future<void> _writeSecure(String key, String value) async {
    try {
      await _secure.write(key: key, value: value);
    } on PlatformException catch (e) {
      if (!isPermanentSecureStorageKeyInvalidation(e)) rethrow;
      // Confirmed single-key crypto corruption: clear only this key and retry once.
      try {
        await _secure.delete(key: key);
      } catch (_) {}
      await _secure.write(key: key, value: value);
    }
  }

  Future<void> _deleteSecure(String key) async {
    try {
      await _secure.delete(key: key);
    } on PlatformException catch (e) {
      if (!isPermanentSecureStorageKeyInvalidation(e)) rethrow;
      // Key is already permanently unusable; never touch unrelated keys.
    }
  }

  @override
  Future<Uint8List> secretKey(String name) async {
    final existing = await _readSecure('key.$name');
    if (existing != null) {
      try {
        return base64.decode(existing);
      } on FormatException {
        await _deleteSecure('key.$name');
      }
    }
    final key = randomBytes(32);
    await _writeSecure('key.$name', base64.encode(key));
    return key;
  }

  @override
  Future<void> deleteSecretKey(String name) => _deleteSecure('key.$name');

  @override
  Future<String?> getSecret(String name) => _readSecure('secret.$name');

  @override
  Future<void> putSecret(String name, String value) => _writeSecure('secret.$name', value);

  @override
  Future<void> deleteSecret(String name) => _deleteSecure('secret.$name');
}
