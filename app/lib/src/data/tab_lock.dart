// Single-tab MLS coordination helper. On Web, uses Web Locks API (`navigator.locks`) plus
// `BroadcastChannel` so two tabs for the same account detect each other and avoid dual-tab MLS
// ratchet/generation collisions. On native platforms (or when Web Locks are unavailable), it is a
// zero-latency no-op.

import 'tab_lock_stub.dart' if (dart.library.js_interop) 'tab_lock_web.dart' as impl;

abstract interface class TabLock {
  /// Attempts to acquire the exclusive session lock for [user] without blocking (`ifAvailable: true`).
  /// Returns `true` if acquired (or if single-tab locks are unsupported here), `false` if another
  /// tab currently owns the session. [onLost] is invoked if another tab takes over the session later.
  Future<bool> acquire(String user, {required void Function() onLost});

  /// Requests any other active tab for [user] to step down and takes over ownership of the lock.
  Future<bool> takeOver(String user, {required void Function() onLost});

  /// Releases any currently held lock and closes the coordination channel.
  Future<void> release();

  void dispose();
}

TabLock createPlatformTabLock() => impl.createTabLock();
