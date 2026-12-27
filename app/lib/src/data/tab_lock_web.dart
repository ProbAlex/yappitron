// Web single-tab coordination using Web Locks API (`navigator.locks.request`) and
// `BroadcastChannel`. Never blocks single-tab boot (uses `{ ifAvailable: true }`) and falls back
// gracefully to no-op if `navigator.locks` is unavailable.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math';

import 'package:web/web.dart' as web;

import 'tab_lock.dart';

class _WebTabLock implements TabLock {
  _WebTabLock() : _tabId = _randomId();

  final String _tabId;
  Completer<void>? _hold;
  web.BroadcastChannel? _channel;
  void Function()? _onLost;
  bool _disposed = false;

  static String _randomId() {
    final r = Random.secure();
    final sb = StringBuffer();
    for (var i = 0; i < 12; i++) {
      sb.write(r.nextInt(16).toRadixString(16));
    }
    return sb.toString();
  }

  static String _lockName(String user) => 'yap-mls-$user';
  static String _channelName(String user) => 'yap-mls-tab-$user';

  JSObject? _locksManager() {
    try {
      final nav = web.window.navigator as JSObject;
      final locks = nav.getProperty<JSAny?>('locks'.toJS);
      if (locks != null && !locks.isUndefinedOrNull && locks.isA<JSObject>()) {
        return locks as JSObject;
      }
    } catch (_) {}
    return null;
  }

  void _openChannel(String user) {
    _closeChannel();
    try {
      final ch = web.BroadcastChannel(_channelName(user));
      ch.onmessage = ((web.MessageEvent event) {
        if (_disposed) return;
        final data = event.data;
        if (data == null || data.isUndefinedOrNull) return;
        final text = data.dartify();
        if (text is String && text.startsWith('takeover:')) {
          final otherId = text.substring('takeover:'.length);
          if (otherId != _tabId && _hold != null && !_hold!.isCompleted) {
            final lost = _onLost;
            _releaseHold();
            lost?.call();
          }
        }
      }).toJS;
      _channel = ch;
    } catch (_) {
      // BroadcastChannel unavailable (e.g. restricted context); Web Locks alone still works.
    }
  }

  void _closeChannel() {
    try {
      _channel?.close();
    } catch (_) {}
    _channel = null;
  }

  void _releaseHold() {
    final h = _hold;
    _hold = null;
    if (h != null && !h.isCompleted) {
      h.complete();
    }
  }

  Future<bool> _requestLock(
    String user, {
    required bool steal,
    required void Function() onLost,
  }) async {
    if (_disposed) return false;
    final locks = _locksManager();
    if (locks == null) return true; // Graceful no-op fallback when Web Locks unavailable.

    _onLost = onLost;
    _openChannel(user);

    final result = Completer<bool>();
    final opts = (steal ? {'steal': true} : {'ifAvailable': true}).jsify();
    final callback = ((JSAny? lock) {
      if (lock == null || lock.isUndefinedOrNull) {
        if (!result.isCompleted) result.complete(false);
        return Future<void>.value().toJS;
      }
      final hold = Completer<void>();
      _hold = hold;
      if (!result.isCompleted) result.complete(true);
      return hold.future.toJS;
    }).toJS;

    try {
      final promise = locks.callMethod<JSPromise<JSAny?>>(
        'request'.toJS,
        _lockName(user).toJS,
        opts,
        callback,
      );
      unawaited(
        promise.toDart.then(
          (_) {},
          onError: (_) {
            // Lock stolen externally or Web Locks unavailable in this context.
            if (!result.isCompleted) {
              result.complete(true);
            } else if (_hold != null && !_hold!.isCompleted && !_disposed) {
              final lost = _onLost;
              _releaseHold();
              lost?.call();
            }
          },
        ),
      );
      return await result.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () => true,
      );
    } catch (_) {
      return true;
    }
  }

  @override
  Future<bool> acquire(String user, {required void Function() onLost}) async {
    await release();
    return _requestLock(user, steal: false, onLost: onLost);
  }

  @override
  Future<bool> takeOver(String user, {required void Function() onLost}) async {
    await release();
    // Notify any active tab first so it pauses realtime cleanly before we steal the lock.
    try {
      final ch = web.BroadcastChannel(_channelName(user));
      ch.postMessage('takeover:$_tabId'.toJS);
      ch.close();
    } catch (_) {}
    // Brief yield for sibling tab BroadcastChannel delivery, then acquire with steal: true.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return _requestLock(user, steal: true, onLost: onLost);
  }

  @override
  Future<void> release() async {
    _releaseHold();
    _closeChannel();
    _onLost = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _releaseHold();
    _closeChannel();
    _onLost = null;
  }
}

TabLock createTabLock() => _WebTabLock();
