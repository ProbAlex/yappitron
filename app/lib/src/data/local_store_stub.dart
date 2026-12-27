import 'dart:typed_data';

import 'local_store_base.dart';

class PlatformStore implements LocalStore {
  static Future<PlatformStore> open() =>
      throw UnsupportedError('No local store for this platform');

  @override
  Future<String?> getString(String key) => throw UnsupportedError('No local store');
  @override
  Future<void> putString(String key, String value) => throw UnsupportedError('No local store');
  @override
  Future<Uint8List?> getBytes(String key) => throw UnsupportedError('No local store');
  @override
  Future<void> putBytes(String key, Uint8List value) => throw UnsupportedError('No local store');
  @override
  Future<void> putBytesBatch(Map<String, Uint8List> entries) => throw UnsupportedError('No local store');
  @override
  Future<void> delete(String key) => throw UnsupportedError('No local store');
  @override
  Future<Uint8List> secretKey(String name) => throw UnsupportedError('No local store');
  @override
  Future<void> deleteSecretKey(String name) => throw UnsupportedError('No local store');
  @override
  Future<String?> getSecret(String name) => throw UnsupportedError('No local store');
  @override
  Future<void> putSecret(String name, String value) => throw UnsupportedError('No local store');
  @override
  Future<void> deleteSecret(String name) => throw UnsupportedError('No local store');
}
