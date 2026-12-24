// Fallback registrar: pushes are never available. Only used when neither dart:io nor the web is
// present, which does not happen in the app's targets.

import 'push_base.dart';

PushRegistrar createPushRegistrar() => const NoPushRegistrar();

class NoPushRegistrar implements PushRegistrar {
  const NoPushRegistrar();

  @override
  bool get supported => false;

  @override
  Future<PushPermission> permission() async => PushPermission.unavailable;

  @override
  Future<PushRegistration?> subscribe(PushConfig cfg) async => null;

  @override
  Future<void> unsubscribe() async {}

  @override
  Stream<String> get onOpenChat => const Stream.empty();

  @override
  Stream<PushRegistration> get onRefresh => const Stream.empty();
}
