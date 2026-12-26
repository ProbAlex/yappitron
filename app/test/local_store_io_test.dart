// Unit tests for PlatformStore iOS Keychain dual-marker upgrade/reinstall reconciliation
// and non-destructive FlutterSecureStorage exception handling (BLOCKER 1).

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappitron/src/data/local_store_io.dart';

class _FakeSecureStore implements SecureKeyValueStore {
  _FakeSecureStore([Map<String, String>? initial])
    : data = Map<String, String>.from(initial ?? const {});

  final Map<String, String> data;
  final List<String> deletedKeys = <String>[];
  int deleteAllCalls = 0;

  PlatformException? Function(String key)? readError;
  PlatformException? Function(String key, String value)? writeError;
  PlatformException? Function(String key)? deleteError;

  @override
  Future<String?> read({required String key}) async {
    final err = readError?.call(key);
    if (err != null) throw err;
    return data[key];
  }

  @override
  Future<void> write({required String key, required String value}) async {
    final err = writeError?.call(key, value);
    if (err != null) throw err;
    data[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    final err = deleteError?.call(key);
    if (err != null) throw err;
    deletedKeys.add(key);
    data.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    deleteAllCalls++;
    data.clear();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Directory> makeTempDir() async {
    final dir = await Directory.systemTemp.createTemp('yap_local_store_io_test_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    return dir;
  }

  group('test_ios_keychain_install_decision', () {
    test('pure decision matrix covers all upgrade, reinstall, relaunch, fresh, and backup cases', () {
      expect(
        decideIosKeychainInstallAction(
          keychainMarker: 'id-1',
          prefsMarker: 'id-1',
          hasPriorUserData: true,
        ),
        IosKeychainInstallAction.keepExisting,
      );
      expect(
        decideIosKeychainInstallAction(
          keychainMarker: 'id-1',
          prefsMarker: 'id-1',
          hasPriorUserData: false,
        ),
        IosKeychainInstallAction.keepExisting,
      );
      expect(
        decideIosKeychainInstallAction(
          keychainMarker: null,
          prefsMarker: null,
          hasPriorUserData: true,
        ),
        IosKeychainInstallAction.migrateUpgrade,
      );
      expect(
        decideIosKeychainInstallAction(
          keychainMarker: 'old-id',
          prefsMarker: null,
          hasPriorUserData: true,
        ),
        IosKeychainInstallAction.migrateUpgrade,
      );
      expect(
        decideIosKeychainInstallAction(
          keychainMarker: 'old-id',
          prefsMarker: null,
          hasPriorUserData: false,
        ),
        IosKeychainInstallAction.clearReinstall,
      );
      expect(
        decideIosKeychainInstallAction(
          keychainMarker: null,
          prefsMarker: null,
          hasPriorUserData: false,
        ),
        IosKeychainInstallAction.clearFreshInstall,
      );
      expect(
        decideIosKeychainInstallAction(
          keychainMarker: null,
          prefsMarker: 'backup-id',
          hasPriorUserData: false,
        ),
        IosKeychainInstallAction.relinkKeychainFromPrefs,
      );
      expect(
        decideIosKeychainInstallAction(
          keychainMarker: null,
          prefsMarker: 'backup-id',
          hasPriorUserData: true,
        ),
        IosKeychainInstallAction.relinkKeychainFromPrefs,
      );
    });

    test('V3.1 upgrade with prior prefs keys preserves Keychain and writes matching markers', () async {
      for (final prefixKey in const [
        'convs.alice',
        'device.alice',
        'msgs.alice.c1',
        'session.alice',
        'settings.alice',
        'hist.alice',
        'lock.hash',
      ]) {
        SharedPreferences.setMockInitialValues({prefixKey: 'existing-data'});
        final prefs = await SharedPreferences.getInstance();
        final vaultDir = await makeTempDir();
        final secure = _FakeSecureStore({
          'key.alice': base64.encode(List<int>.filled(32, 7)),
          'secret.alice': 'session-token-v31',
          'hist.alice': 'history-key-v31',
        });

        final action = await reconcileIosKeychainInstall(
          prefs: prefs,
          vaultDir: vaultDir,
          secure: secure,
          generateId: () => 'upgrade-marker-1',
        );

        expect(action, IosKeychainInstallAction.migrateUpgrade, reason: 'prefix $prefixKey');
        expect(secure.deleteAllCalls, 0, reason: 'upgrade must NEVER wipe Keychain ($prefixKey)');
        expect(secure.data['key.alice'], base64.encode(List<int>.filled(32, 7)));
        expect(secure.data['secret.alice'], 'session-token-v31');
        expect(secure.data['hist.alice'], 'history-key-v31');
        expect(secure.data[iosKeychainInstallMarkerKey], 'upgrade-marker-1');
        expect(prefs.getString(iosPrefsInstallMarkerKey), 'upgrade-marker-1');
      }
    });

    test('V3.1 upgrade detected via existing .bin files in vaultDir preserves Keychain', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final vaultDir = await makeTempDir();
      await File('${vaultDir.path}${Platform.pathSeparator}Y29udnMuYWxpY2U.bin')
          .writeAsBytes([1, 2, 3, 4]);

      final secure = _FakeSecureStore({
        'key.alice': base64.encode(List<int>.filled(32, 9)),
        'secret.alice': 'token-from-vault-upgrade',
      });

      final action = await reconcileIosKeychainInstall(
        prefs: prefs,
        vaultDir: vaultDir,
        secure: secure,
        generateId: () => 'vault-upgrade-id',
      );

      expect(action, IosKeychainInstallAction.migrateUpgrade);
      expect(secure.deleteAllCalls, 0);
      expect(secure.data['key.alice'], base64.encode(List<int>.filled(32, 9)));
      expect(secure.data['secret.alice'], 'token-from-vault-upgrade');
      expect(secure.data[iosKeychainInstallMarkerKey], 'vault-upgrade-id');
      expect(prefs.getString(iosPrefsInstallMarkerKey), 'vault-upgrade-id');
    });

    test('uninstall + reinstall after marker creation clears orphaned Keychain once and writes new matching markers', () async {
      // Simulate post-uninstall state: Keychain still holds previous install marker and secrets,
      // while SharedPreferences and yap_vault/ were wiped by iOS uninstall.
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final vaultDir = await makeTempDir();
      final secure = _FakeSecureStore({
        iosKeychainInstallMarkerKey: 'previous-install-id',
        'key.alice': base64.encode(List<int>.filled(32, 3)),
        'secret.alice': 'orphaned-token',
      });

      final action = await reconcileIosKeychainInstall(
        prefs: prefs,
        vaultDir: vaultDir,
        secure: secure,
        generateId: () => 'reinstalled-id',
      );

      expect(action, IosKeychainInstallAction.clearReinstall);
      expect(secure.deleteAllCalls, 1);
      expect(secure.data.containsKey('key.alice'), isFalse);
      expect(secure.data.containsKey('secret.alice'), isFalse);
      expect(secure.data[iosKeychainInstallMarkerKey], 'reinstalled-id');
      expect(prefs.getString(iosPrefsInstallMarkerKey), 'reinstalled-id');

      // Next launch with matching markers is an ordinary relaunch and does NOT clear again.
      secure.data['key.bob'] = base64.encode(List<int>.filled(32, 5));
      final relaunch = await reconcileIosKeychainInstall(
        prefs: prefs,
        vaultDir: vaultDir,
        secure: secure,
      );
      expect(relaunch, IosKeychainInstallAction.keepExisting);
      expect(secure.deleteAllCalls, 1);
      expect(secure.data['key.bob'], base64.encode(List<int>.filled(32, 5)));
    });

    test('ordinary relaunch with matching markers never calls deleteAll and preserves all keys', () async {
      SharedPreferences.setMockInitialValues({
        iosPrefsInstallMarkerKey: 'stable-id-42',
      });
      final prefs = await SharedPreferences.getInstance();
      final vaultDir = await makeTempDir();
      final secure = _FakeSecureStore({
        iosKeychainInstallMarkerKey: 'stable-id-42',
        'key.alice': base64.encode(List<int>.filled(32, 11)),
        'secret.alice': 'live-session',
      });

      final action = await reconcileIosKeychainInstall(
        prefs: prefs,
        vaultDir: vaultDir,
        secure: secure,
      );

      expect(action, IosKeychainInstallAction.keepExisting);
      expect(secure.deleteAllCalls, 0);
      expect(secure.data['key.alice'], base64.encode(List<int>.filled(32, 11)));
      expect(secure.data['secret.alice'], 'live-session');
      expect(secure.data[iosKeychainInstallMarkerKey], 'stable-id-42');
      expect(prefs.getString(iosPrefsInstallMarkerKey), 'stable-id-42');
    });

    test('brand-new fresh install clears stray entries once and writes matching markers', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final vaultDir = await makeTempDir();
      final secure = _FakeSecureStore({
        'secret.stale': 'orphan',
      });

      final action = await reconcileIosKeychainInstall(
        prefs: prefs,
        vaultDir: vaultDir,
        secure: secure,
        generateId: () => 'fresh-install-id',
      );

      expect(action, IosKeychainInstallAction.clearFreshInstall);
      expect(secure.deleteAllCalls, 1);
      expect(secure.data.containsKey('secret.stale'), isFalse);
      expect(secure.data[iosKeychainInstallMarkerKey], 'fresh-install-id');
      expect(prefs.getString(iosPrefsInstallMarkerKey), 'fresh-install-id');
    });

    test('prefs-marker-only restored backup re-links Keychain marker without calling deleteAll', () async {
      SharedPreferences.setMockInitialValues({
        iosPrefsInstallMarkerKey: 'restored-backup-id',
      });
      final prefs = await SharedPreferences.getInstance();
      final vaultDir = await makeTempDir();
      final secure = _FakeSecureStore({
        'key.alice': base64.encode(List<int>.filled(32, 13)),
        'hist.alice': 'preserved-history-key',
      });

      final action = await reconcileIosKeychainInstall(
        prefs: prefs,
        vaultDir: vaultDir,
        secure: secure,
      );

      expect(action, IosKeychainInstallAction.relinkKeychainFromPrefs);
      expect(secure.deleteAllCalls, 0);
      expect(secure.data['key.alice'], base64.encode(List<int>.filled(32, 13)));
      expect(secure.data['hist.alice'], 'preserved-history-key');
      expect(secure.data[iosKeychainInstallMarkerKey], 'restored-backup-id');
      expect(prefs.getString(iosPrefsInstallMarkerKey), 'restored-backup-id');
    });

    test('fails closed without deleting anything if Keychain marker read throws', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final vaultDir = await makeTempDir();
      final secure = _FakeSecureStore({
        'key.alice': base64.encode(List<int>.filled(32, 15)),
      })..readError = (_) => PlatformException(code: 'errSecInteractionNotAllowed', message: 'locked');

      final action = await reconcileIosKeychainInstall(
        prefs: prefs,
        vaultDir: vaultDir,
        secure: secure,
      );

      expect(action, isNull);
      expect(secure.deleteAllCalls, 0);
      expect(secure.deletedKeys, isEmpty);
      expect(secure.data['key.alice'], base64.encode(List<int>.filled(32, 15)));
    });
  });

  group('test_secure_storage_exception_safety', () {
    test('transient PlatformException on read does not overwrite key.alice or delete any keys', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final vaultDir = await makeTempDir();
      final originalAliceKey = base64.encode(List<int>.generate(32, (i) => i + 1));
      final secure = _FakeSecureStore({
        'key.alice': originalAliceKey,
        'secret.alice': 'token-alice',
        'hist.alice': 'hist-alice',
      })..readError = (_) => PlatformException(code: 'storage_error', message: 'transient I/O');

      final store = PlatformStore.forTesting(
        prefs: prefs,
        vaultDir: vaultDir,
        secureStore: secure,
      );

      await expectLater(
        store.secretKey('alice'),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'storage_error')),
      );
      await expectLater(
        store.getSecret('alice'),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'storage_error')),
      );

      expect(secure.deleteAllCalls, 0);
      expect(secure.deletedKeys, isEmpty);
      expect(secure.data['key.alice'], originalAliceKey);
      expect(secure.data['secret.alice'], 'token-alice');
      expect(secure.data['hist.alice'], 'hist-alice');
    });

    test('transient PlatformException on write or delete preserves key.alice and hist.alice', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final vaultDir = await makeTempDir();
      final originalAliceKey = base64.encode(List<int>.generate(32, (i) => 255 - i));
      final secure = _FakeSecureStore({
        'key.alice': originalAliceKey,
        'secret.alice': 'token-alice',
        'hist.alice': 'hist-alice',
      });
      secure.writeError = (_, _) => PlatformException(code: 'storage_error', message: 'transient I/O');
      secure.deleteError = (_) => PlatformException(code: 'storage_error', message: 'transient I/O');

      final store = PlatformStore.forTesting(
        prefs: prefs,
        vaultDir: vaultDir,
        secureStore: secure,
      );

      await expectLater(
        store.putSecret('alice', 'new-token'),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'storage_error')),
      );
      await expectLater(
        store.deleteSecret('alice'),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'storage_error')),
      );

      expect(secure.deleteAllCalls, 0);
      expect(secure.deletedKeys, isEmpty);
      expect(secure.data['key.alice'], originalAliceKey);
      expect(secure.data['secret.alice'], 'token-alice');
      expect(secure.data['hist.alice'], 'hist-alice');
    });

    test('confirmed BadPaddingException on read deletes only the single corrupted key, never deleteAll', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final vaultDir = await makeTempDir();
      final originalAliceKey = base64.encode(List<int>.generate(32, (i) => i + 10));
      final secure = _FakeSecureStore({
        'key.alice': originalAliceKey,
        'secret.alice': 'token-alice',
        'hist.alice': 'hist-alice',
        'secret.corrupt': 'unreadable-ciphertext',
      })..readError = (key) => key == 'secret.corrupt'
          ? PlatformException(
              code: 'Exception encountered',
              message: 'javax.crypto.BadPaddingException: error:1e000065:Cipher functions:OPENSSL_internal:BAD_DECRYPT',
            )
          : null;

      final store = PlatformStore.forTesting(
        prefs: prefs,
        vaultDir: vaultDir,
        secureStore: secure,
      );

      final result = await store.getSecret('corrupt');
      expect(result, isNull);
      expect(secure.deleteAllCalls, 0);
      expect(secure.deletedKeys, ['secret.corrupt']);
      expect(secure.data.containsKey('secret.corrupt'), isFalse);
      expect(secure.data['key.alice'], originalAliceKey);
      expect(secure.data['secret.alice'], 'token-alice');
      expect(secure.data['hist.alice'], 'hist-alice');
    });

    test('confirmed permanent crypto error on write deletes only that single key and retries once', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final vaultDir = await makeTempDir();
      final originalAliceKey = base64.encode(List<int>.generate(32, (i) => i + 20));
      var failedOnce = false;
      final secure = _FakeSecureStore({
        'key.alice': originalAliceKey,
        'hist.alice': 'hist-alice',
        'secret.bob': 'corrupted-entry',
      })..writeError = (key, _) {
          if (key == 'secret.bob' && !failedOnce) {
            failedOnce = true;
            return PlatformException(
              code: 'Exception encountered',
              message: 'javax.crypto.AEADBadTagException: Tag mismatch',
            );
          }
          return null;
        };

      final store = PlatformStore.forTesting(
        prefs: prefs,
        vaultDir: vaultDir,
        secureStore: secure,
      );

      await store.putSecret('bob', 'fresh-bob-token');
      expect(secure.deleteAllCalls, 0);
      expect(secure.deletedKeys, ['secret.bob']);
      expect(secure.data['secret.bob'], 'fresh-bob-token');
      expect(secure.data['key.alice'], originalAliceKey);
      expect(secure.data['hist.alice'], 'hist-alice');
    });

    test('isPermanentSecureStorageKeyInvalidation classifies permanent crypto errors vs transient errors', () {
      for (final msg in const [
        'javax.crypto.BadPaddingException',
        'javax.crypto.AEADBadTagException: tag mismatch',
        'java.security.InvalidKeyException: Keystore operation failed',
        'android.security.keystore.KeyPermanentlyInvalidatedException',
        'javax.crypto.IllegalBlockSizeException',
        'java.security.SignatureException: invalid signature',
      ]) {
        expect(
          isPermanentSecureStorageKeyInvalidation(PlatformException(code: 'err', message: msg)),
          isTrue,
          reason: msg,
        );
      }
      for (final err in [
        PlatformException(code: 'storage_error', message: 'transient I/O'),
        PlatformException(code: 'errSecInteractionNotAllowed', message: 'User interaction is not allowed'),
        PlatformException(code: 'channel-error', message: 'Unable to establish connection'),
      ]) {
        expect(
          isPermanentSecureStorageKeyInvalidation(err),
          isFalse,
          reason: '${err.code}: ${err.message}',
        );
      }
    });
  });
}
