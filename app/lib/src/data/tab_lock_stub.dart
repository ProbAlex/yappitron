import 'tab_lock.dart';

class _StubTabLock implements TabLock {
  @override
  Future<bool> acquire(String user, {required void Function() onLost}) async => true;

  @override
  Future<bool> takeOver(String user, {required void Function() onLost}) async => true;

  @override
  Future<void> release() async {}

  @override
  void dispose() {}
}

TabLock createTabLock() => _StubTabLock();
