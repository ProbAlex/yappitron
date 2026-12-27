// The native registrar (dart:io). Direct APNs runs on iOS without Firebase; Firebase (FCM) runs
// on Android (and as an optional iOS fallback when the server has FCM on and APNs off) when the
// build was given its Firebase values with --dart-define. Everywhere else (Linux, macOS, Windows,
// the VM tests) this is a no-op with supported == false.
//
// The Firebase code is a deferred import: it is loaded only when actually needed on a phone, so
// tests, desktop runs, and direct-APNs iOS builds never touch it.

import 'dart:async';
import 'dart:io';

import 'push_apns_ios.dart';
import 'push_base.dart';
import 'push_fcm.dart' deferred as fcm;

const _apiKey = String.fromEnvironment('YAP_FIREBASE_API_KEY');
const _appId = String.fromEnvironment('YAP_FIREBASE_APP_ID');
const _senderId = String.fromEnvironment('YAP_FIREBASE_SENDER_ID');
const _projectId = String.fromEnvironment('YAP_FIREBASE_PROJECT_ID');

PushRegistrar createPushRegistrar() => NativePushRegistrar();

/// True when direct APNs is available on this platform.
bool get _apnsHere => Platform.isIOS;

/// True when this build can use Firebase: a phone platform and all four values given.
bool get _firebaseHere =>
    (Platform.isIOS || Platform.isAndroid) &&
    _apiKey.isNotEmpty &&
    _appId.isNotEmpty &&
    _senderId.isNotEmpty &&
    _projectId.isNotEmpty;

String get _platform => Platform.isIOS ? 'ios' : 'android';

class NativePushRegistrar implements PushRegistrar, ApnsAwarePushRegistrar {
  NativePushRegistrar() {
    if (_apnsHere) _startApns();
    if (_firebaseHere && !_apnsHere) _startFcm();
  }

  final _opens = StreamController<String>();
  final _refresh = StreamController<PushRegistration>.broadcast();
  final ApnsIosBridge _apns = ApnsIosBridge();
  Future<FcmPort>? _bridgeFuture;
  bool _fcmStarted = false;

  Future<FcmPort> _bridge() => _bridgeFuture ??= () async {
    await fcm.loadLibrary();
    return fcm.startFcm(apiKey: _apiKey, appId: _appId, senderId: _senderId, projectId: _projectId);
  }();

  void _startApns() {
    _apns.openedChats.listen(_opens.add);
    _apns.tokenRefresh.listen(_refresh.add);
    unawaited(
      _apns.init().then((initial) {
        if (initial != null && initial.isNotEmpty) {
          _opens.add(initial);
        }
      }).catchError((Object _) {}),
    );
  }

  void _startFcm() {
    if (_fcmStarted) return;
    _fcmStarted = true;
    unawaited(
      () async {
        final bridge = await _bridge();
        bridge.openedChats.listen(_opens.add);
        bridge.tokenRefresh.listen((token) => _refresh.add(FcmRegistration(token: token, platform: _platform)));
      }().catchError((Object _) {}),
    );
  }

  @override
  bool get supported => _apnsHere || _firebaseHere;

  @override
  bool acceptsServerConfig({required bool fcm, required bool apns}) {
    if (_apnsHere) return apns || (fcm && _firebaseHere);
    if (Platform.isAndroid) return fcm && _firebaseHere;
    return false;
  }

  @override
  Future<PushPermission> permission() async {
    if (!supported) return PushPermission.unavailable;
    if (_apnsHere) return _apns.permissionState();
    return (await _bridge()).permissionState();
  }

  @override
  Future<PushRegistration?> subscribe(PushConfig cfg) async {
    if (!supported) return null;
    if (_apnsHere && cfg.apns) {
      return _apns.requestAndGetToken();
    }
    if ((!_apnsHere || !cfg.apns) && cfg.fcm && _firebaseHere) {
      _startFcm();
      final token = await (await _bridge()).requestAndGetToken();
      return token == null ? null : FcmRegistration(token: token, platform: _platform);
    }
    return null;
  }

  @override
  Future<void> unsubscribe() async {
    if (!supported) return;
    if (_apnsHere) {
      await _apns.unregister();
    }
    if (_bridgeFuture != null) {
      await (await _bridge()).deleteToken();
    }
  }

  @override
  Future<void> setActiveConversation(String? conversationId) async {
    if (!_apnsHere) return;
    await _apns.setActiveConversation(conversationId);
  }

  @override
  Future<void> clearBadge() async {
    if (!_apnsHere) return;
    await _apns.clearBadge();
  }

  @override
  Stream<String> get onOpenChat => _opens.stream;

  @override
  Stream<PushRegistration> get onRefresh => _refresh.stream;
}
