// On-device storage interface and in-memory implementation.
// Sensitive values are sealed by the Rust core (ChaCha20-Poly1305) under a random 32-byte key
// that lives in the platform keystore (Keychain, Android Keystore, libsecret, Windows Credential
// Manager). On the web there is no hardware keystore: the key is kept in browser storage, which
// protects against casual disk access only (see docs/THREAT_MODEL.md).

import 'dart:math';
import 'dart:typed_data';

/// Thrown when underlying local storage encounters a transient I/O or IndexedDB failure (such as
/// a timeout or aborted transaction) so callers can recover cleanly without mistaking it for a
/// legitimately absent key.
class StorageTransientException implements Exception {
  StorageTransientException(this.message, {this.cause});
  final String message;
  final Object? cause;

  @override
  String toString() => 'StorageTransientException: $message';
}

abstract interface class LocalStore {
  Future<String?> getString(String key);
  Future<void> putString(String key, String value);
  Future<Uint8List?> getBytes(String key);
  Future<void> putBytes(String key, Uint8List value);

  /// Persists multiple binary records together. On Web this commits inside a single atomic
  /// IndexedDB `readwrite` transaction so MLS state, messages, and conversation metadata cannot
  /// split-brain across a refresh or tab kill.
  Future<void> putBytesBatch(Map<String, Uint8List> entries);
  Future<void> delete(String key);

  /// A random 32-byte key for [name], created on first use and kept in the platform keystore.
  Future<Uint8List> secretKey(String name);

  /// Forget a key made by [secretKey] (account deletion). Nothing sealed under it may remain.
  Future<void> deleteSecretKey(String name);

  /// A short secret string (a session token) kept in the platform keystore.
  Future<String?> getSecret(String name);
  Future<void> putSecret(String name, String value);
  Future<void> deleteSecret(String name);
}

Uint8List randomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

/// In-memory store for tests.
class MemoryStore implements LocalStore {
  final _strings = <String, String>{};
  final _bytes = <String, Uint8List>{};
  final _secrets = <String, String>{};
  final _keys = <String, Uint8List>{};

  @override
  Future<String?> getString(String key) async => _strings[key];
  @override
  Future<void> putString(String key, String value) async => _strings[key] = value;
  @override
  Future<Uint8List?> getBytes(String key) async => _bytes[key];
  @override
  Future<void> putBytes(String key, Uint8List value) async => _bytes[key] = value;
  @override
  Future<void> putBytesBatch(Map<String, Uint8List> entries) async {
    for (final e in entries.entries) {
      await putBytes(e.key, e.value);
    }
  }
  @override
  Future<void> delete(String key) async {
    _strings.remove(key);
    _bytes.remove(key);
  }

  @override
  Future<Uint8List> secretKey(String name) async => _keys.putIfAbsent(name, () => randomBytes(32));
  @override
  Future<void> deleteSecretKey(String name) async => _keys.remove(name);
  @override
  Future<String?> getSecret(String name) async => _secrets[name];
  @override
  Future<void> putSecret(String name, String value) async => _secrets[name] = value;
  @override
  Future<void> deleteSecret(String name) async => _secrets.remove(name);
}
