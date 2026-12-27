// Web storage: small settings strings stay in SharedPreferences (localStorage), while sealed
// binary vaults (MLS device state, conversations, messages, settings) live in IndexedDB
// (`yappitron_vault`, objectStore `blobs`) as raw Uint8Lists — zero base64 overhead and gigabyte
// quota instead of localStorage's ~5 MB cap. Any legacy base64 entry still in SharedPreferences
// is transparently migrated to IndexedDB on first read and removed from localStorage.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;

import 'local_store_base.dart';

const _dbName = 'yappitron_vault';
const _storeName = 'blobs';
const _fallbackMarkerPrefix = '_yap_idb_fb.';
// Bounded timeouts so a wedged mobile Safari IndexedDB process never stalls app startup.
const _idbOpenTimeout = Duration(milliseconds: 2500);
const _idbOpTimeout = Duration(seconds: 3);

class PlatformStore implements LocalStore {
  PlatformStore._(this._prefs, web.IDBDatabase? db) {
    _attachDb(db);
  }

  static Future<PlatformStore> open() async {
    final prefs = await SharedPreferences.getInstance();
    final store = PlatformStore._(prefs, null);
    // Warm IndexedDB in the background so first paint never blocks on WebKit's storage daemon;
    // subsequent byte reads/writes await the same bounded Future via _ensureDb().
    unawaited(store._ensureDb());
    return store;
  }

  final SharedPreferences _prefs;
  web.IDBDatabase? _db;
  Future<web.IDBDatabase?>? _opening;
  bool _idbEverOpened = false;
  final _secure = const FlutterSecureStorage();

  void _attachDb(web.IDBDatabase? db) {
    _db = db;
    if (db == null) return;
    _idbEverOpened = true;
    db.onversionchange = ((web.Event _) {
      if (identical(_db, db)) _db = null;
      try {
        db.close();
      } catch (_) {}
    }).toJS;
    db.onclose = ((web.Event _) {
      if (identical(_db, db)) _db = null;
    }).toJS;
  }

  void _invalidateDb(web.IDBDatabase db) {
    if (identical(_db, db)) _db = null;
    try {
      db.close();
    } catch (_) {}
  }

  Future<web.IDBDatabase?> _ensureDb() async {
    if (_db != null) return _db;
    final inflight = _opening;
    if (inflight != null) return inflight;
    final fut = _openDb().then((db) {
      _attachDb(db);
      return _db;
    }).whenComplete(() {
      _opening = null;
    });
    _opening = fut;
    return fut;
  }

  static Future<web.IDBDatabase?> _openDb() async {
    try {
      final completer = Completer<web.IDBDatabase?>();
      final req = web.window.indexedDB.open(_dbName, 1);
      req.onupgradeneeded = ((web.Event _) {
        final db = req.result as web.IDBDatabase;
        if (!db.objectStoreNames.contains(_storeName)) {
          db.createObjectStore(_storeName);
        }
      }).toJS;
      req.onsuccess = ((web.Event _) {
        final db = req.result as web.IDBDatabase;
        if (!completer.isCompleted) {
          completer.complete(db);
        } else {
          // Timed out earlier: close the late handle so it cannot block future upgrades.
          try {
            db.close();
          } catch (_) {}
        }
      }).toJS;
      req.onerror = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(null);
      }).toJS;
      req.onblocked = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(null);
      }).toJS;
      return await completer.future.timeout(_idbOpenTimeout, onTimeout: () => null);
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _idbGet(String key, {bool retry = true}) async {
    final db = await _ensureDb();
    if (db == null) {
      if (_idbEverOpened) {
        throw StorageTransientException('IndexedDB temporarily unavailable while reading $key');
      }
      return null;
    }
    try {
      final tx = db.transaction(_storeName.toJS, 'readonly');
      final req = tx.objectStore(_storeName).get(key.toJS);
      final completer = Completer<Uint8List?>();
      req.onsuccess = ((web.Event _) {
        if (completer.isCompleted) return;
        final res = req.result;
        if (res == null || res.isUndefinedOrNull) {
          completer.complete(null);
        } else if (res.isA<JSUint8Array>()) {
          completer.complete((res as JSUint8Array).toDart);
        } else if (res.isA<JSArrayBuffer>()) {
          completer.complete((res as JSArrayBuffer).toDart.asUint8List());
        } else {
          completer.complete(null);
        }
      }).toJS;
      req.onerror = ((web.Event _) {
        if (!completer.isCompleted) {
          completer.completeError(StorageTransientException('IndexedDB read error for $key'));
        }
      }).toJS;
      tx.onabort = ((web.Event _) {
        if (!completer.isCompleted) {
          completer.completeError(StorageTransientException('IndexedDB read aborted for $key'));
        }
      }).toJS;
      tx.onerror = ((web.Event _) {
        if (!completer.isCompleted) {
          completer.completeError(StorageTransientException('IndexedDB transaction error for $key'));
        }
      }).toJS;
      return await completer.future.timeout(_idbOpTimeout, onTimeout: () {
        _invalidateDb(db);
        throw StorageTransientException('IndexedDB read timed out for $key');
      });
    } catch (e) {
      _invalidateDb(db);
      if (retry) return _idbGet(key, retry: false);
      if (e is StorageTransientException) rethrow;
      throw StorageTransientException('IndexedDB read failed for $key', cause: e);
    }
  }

  Future<bool> _idbPutBatch(Map<String, Uint8List> entries, {bool retry = true}) async {
    if (entries.isEmpty) return true;
    final db = await _ensureDb();
    if (db == null) return false;
    try {
      final tx = db.transaction(_storeName.toJS, 'readwrite');
      final store = tx.objectStore(_storeName);
      for (final e in entries.entries) {
        // Copy into a standalone typed array before writing to IndexedDB.
        final copy = Uint8List.fromList(e.value);
        store.put(copy.toJS, e.key.toJS);
      }
      final completer = Completer<bool>();
      tx.oncomplete = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(true);
      }).toJS;
      tx.onerror = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(false);
      }).toJS;
      tx.onabort = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(false);
      }).toJS;
      return await completer.future.timeout(_idbOpTimeout, onTimeout: () {
        _invalidateDb(db);
        return false;
      });
    } catch (_) {
      _invalidateDb(db);
      if (retry) return _idbPutBatch(entries, retry: false);
      return false;
    }
  }

  Future<bool> _idbPut(String key, Uint8List value, {bool retry = true}) async {
    final db = await _ensureDb();
    if (db == null) return false;
    try {
      final tx = db.transaction(_storeName.toJS, 'readwrite');
      // Copy into a standalone typed array before writing to IndexedDB.
      final copy = Uint8List.fromList(value);
      tx.objectStore(_storeName).put(copy.toJS, key.toJS);
      final completer = Completer<bool>();
      tx.oncomplete = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(true);
      }).toJS;
      tx.onerror = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(false);
      }).toJS;
      tx.onabort = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(false);
      }).toJS;
      return await completer.future.timeout(_idbOpTimeout, onTimeout: () {
        _invalidateDb(db);
        return false;
      });
    } catch (_) {
      _invalidateDb(db);
      if (retry) return _idbPut(key, value, retry: false);
      return false;
    }
  }

  Future<bool> _idbDelete(String key, {bool retry = true}) async {
    final db = await _ensureDb();
    if (db == null) return false;
    try {
      final tx = db.transaction(_storeName.toJS, 'readwrite');
      tx.objectStore(_storeName).delete(key.toJS);
      final completer = Completer<bool>();
      tx.oncomplete = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(true);
      }).toJS;
      tx.onerror = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(false);
      }).toJS;
      tx.onabort = ((web.Event _) {
        if (!completer.isCompleted) completer.complete(false);
      }).toJS;
      return await completer.future.timeout(_idbOpTimeout, onTimeout: () {
        _invalidateDb(db);
        return false;
      });
    } catch (_) {
      _invalidateDb(db);
      if (retry) return _idbDelete(key, retry: false);
      return false;
    }
  }

  String _fallbackKey(String key) => '$_fallbackMarkerPrefix$key';

  @override
  Future<String?> getString(String key) async => _prefs.getString(key);

  @override
  Future<void> putString(String key, String value) => _prefs.setString(key, value);

  @override
  Future<Uint8List?> getBytes(String key) async {
    final fbKey = _fallbackKey(key);
    if (_prefs.getBool(fbKey) == true) {
      // A prior write fell back to localStorage because IndexedDB failed; prefer it over any
      // stale IndexedDB entry so MLS state can never roll back, and repair IndexedDB when ready.
      final fallback = _prefs.getString(key);
      if (fallback != null) {
        try {
          final bytes = base64.decode(fallback);
          if (await _idbPut(key, bytes)) {
            await _prefs.remove(fbKey);
            await _prefs.remove(key);
          }
          return bytes;
        } on FormatException {
          await _prefs.remove(fbKey);
          await _prefs.remove(key);
        }
      } else {
        await _prefs.remove(fbKey);
      }
    }
    final fromIdb = await _idbGet(key);
    if (fromIdb != null) return fromIdb;
    final legacy = _prefs.getString(key);
    if (legacy == null) return null;
    final Uint8List bytes;
    try {
      bytes = base64.decode(legacy);
    } on FormatException {
      return null;
    }
    if (await _idbPut(key, bytes)) {
      await _prefs.remove(key);
    }
    return bytes;
  }

  @override
  Future<void> putBytes(String key, Uint8List value) async {
    final fbKey = _fallbackKey(key);
    if (await _idbPut(key, value)) {
      if (_prefs.containsKey(fbKey)) await _prefs.remove(fbKey);
      if (_prefs.containsKey(key)) await _prefs.remove(key);
      return;
    }
    // Remove any older IndexedDB record before falling back to localStorage, and mark the
    // fallback authoritative so a stale IDB record can never shadow newer MLS state on reload.
    await _idbDelete(key);
    await _prefs.setString(key, base64.encode(value));
    await _prefs.setBool(fbKey, true);
  }

  @override
  Future<void> putBytesBatch(Map<String, Uint8List> entries) async {
    if (entries.isEmpty) return;
    if (entries.length == 1) {
      final only = entries.entries.first;
      return putBytes(only.key, only.value);
    }
    if (await _idbPutBatch(entries)) {
      for (final key in entries.keys) {
        final fbKey = _fallbackKey(key);
        if (_prefs.containsKey(fbKey)) await _prefs.remove(fbKey);
        if (_prefs.containsKey(key)) await _prefs.remove(key);
      }
      return;
    }
    // Atomic IDB write failed: fall back per entry so data is still persisted safely.
    for (final entry in entries.entries) {
      await putBytes(entry.key, entry.value);
    }
  }

  @override
  Future<void> delete(String key) async {
    await _idbDelete(key);
    await _prefs.remove(_fallbackKey(key));
    await _prefs.remove(key);
  }

  @override
  Future<Uint8List> secretKey(String name) async {
    final existing = await _secure.read(key: 'key.$name');
    if (existing != null) return base64.decode(existing);
    final key = randomBytes(32);
    await _secure.write(key: 'key.$name', value: base64.encode(key));
    return key;
  }

  @override
  Future<void> deleteSecretKey(String name) => _secure.delete(key: 'key.$name');

  @override
  Future<String?> getSecret(String name) => _secure.read(key: 'secret.$name');

  @override
  Future<void> putSecret(String name, String value) => _secure.write(key: 'secret.$name', value: value);

  @override
  Future<void> deleteSecret(String name) => _secure.delete(key: 'secret.$name');
}
