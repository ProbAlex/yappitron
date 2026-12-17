// The native registrar (dart:io). Firebase (FCM, and APNs behind it on iOS) runs only on iOS and
// Android, and only when the build was given its Firebase values with --dart-define. Everywhere
// else (Linux, macOS, Windows, the VM tests) this is a no-op with supported == false.
//
// The Firebase code is a deferred import: it is loaded the first time the registrar is actually
// used on a phone, so tests and desktop runs never touch it.

import 'dart:async';
import 'dart:io';

import 'push_base.dart';
import 'push_fcm.dart' deferred as fcm;

const _apiKey = String.fromEnvironment('YAP_FIREBASE_API_KEY');
const _appId = String.fromEnvironment('YAP_FIREBASE_APP_ID');
const _senderId = String.fromEnvironment('YAP_FIREBASE_SENDER_ID');
const _projectId = String.fromEnvironment('YAP_FIREBASE_PROJECT_ID');

PushRegistrar createPushRegistrar() => NativePushRegistrar();

/// True when this build can use Firebase: a phone platform and all four values given.
bool get _firebaseHere =>
    (Platform.isIOS || Platform.isAndroid) &&
    _apiKey.isNotEmpty &&
    _appId.isNotEmpty &&
    _senderId.isNotEmpty &&
    _projectId.isNotEmpty;

String get _platform => Platform.isIOS ? 'ios' : 'android';

class NativePushRegistrar implements PushRegistrar {
  NativePushRegistrar() {
    if (_firebaseHere) _start();
  }

  final _opens = StreamController<String>();
  final _refresh = StreamController<PushRegistration>.broadcast();
  Future<FcmPort>? _bridgeFuture;

  Future<FcmPort> _bridge() => _bridgeFuture ??= () async {
    await fcm.loadLibrary();
    return fcm.startFcm(apiKey: _apiKey, appId: _appId, senderId: _senderId, projectId: _projectId);
  }();

  void _start() {
    unawaited(
      () async {
        final bridge = await _bridge();
        bridge.openedChats.listen(_opens.add);
        bridge.tokenRefresh.listen((token) => _refresh.add(FcmRegistration(token: token, platform: _platform)));
      }().catchError((Object _) {}),
    );
  }

  @override
  bool get supported => _firebaseHere;

  @override
  Future<PushPermission> permission() async {
    if (!supported) return PushPermission.unavailable;
    return (await _bridge()).permissionState();
  }

  @override
  Future<PushRegistration?> subscribe(PushConfig cfg) async {
    if (!supported) return null;
    final token = await (await _bridge()).requestAndGetToken();
    return token == null ? null : FcmRegistration(token: token, platform: _platform);
  }

  @override
  Future<void> unsubscribe() async {
    if (!supported) return;
    await (await _bridge()).deleteToken();
  }

  @override
  Stream<String> get onOpenChat => _opens.stream;

  @override
  Stream<PushRegistration> get onRefresh => _refresh.stream;
}
