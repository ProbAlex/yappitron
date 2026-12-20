// Web Push in a desktop browser: a service worker (/sw.js) receives pushes, the browser's
// PushManager makes the subscription. Phone and tablet browsers are not supported (see
// isDesktopBrowser). Nothing here loads a third-party script or contacts another origin: the push
// service is called by the server, and the browser talks to it on its own.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import '../api/api_client.dart' show b64d, b64e;
import 'push_base.dart';

PushRegistrar createPushRegistrar() => WebPushRegistrar();

class WebPushRegistrar implements PushRegistrar {
  WebPushRegistrar() {
    _attachMessageListener();
    _takeOpenQuery();
  }

  /// Single subscription, so chat ids that arrive before the app listens are kept.
  final _opens = StreamController<String>();

  JSObject get _nav => web.window.navigator as JSObject;
  JSObject get _win => web.window as JSObject;

  @override
  bool get supported {
    if (!_nav.has('serviceWorker') || !_win.has('PushManager') || !_win.has('Notification')) {
      return false;
    }
    return isDesktopBrowser(
      userAgent: web.window.navigator.userAgent,
      hasCoarsePointer: web.window.matchMedia('(pointer: coarse)').matches,
      width: web.window.innerWidth.toDouble(),
      uaMobile: _uaMobile(),
    );
  }

  bool _uaMobile() {
    if (!_nav.has('userAgentData')) return false;
    final data = _nav['userAgentData'];
    if (data == null || !data.isA<JSObject>()) {
      return false;
    }
    final mobile = (data as JSObject)['mobile'];
    return mobile != null && mobile.isA<JSBoolean>() && (mobile as JSBoolean).toDart;
  }

  String _permissionText() {
    final n = _win['Notification'] as JSObject;
    return (n['permission'] as JSString).toDart;
  }

  @override
  Future<PushPermission> permission() async {
    if (!supported) return PushPermission.unavailable;
    return switch (_permissionText()) {
      'granted' => PushPermission.granted,
      'denied' => PushPermission.denied,
      _ => PushPermission.prompt,
    };
  }

  @override
  Future<PushRegistration?> subscribe(PushConfig cfg) async {
    final key = cfg.vapidPublic;
    if (!supported || key == null || key.isEmpty) return null;
    // First, before any await: browsers only show the prompt while the tap is still fresh.
    if (_permissionText() == 'default') {
      final n = _win['Notification'] as JSObject;
      final answer = await n.callMethod<JSPromise<JSString>>('requestPermission'.toJS).toDart;
      if (answer.toDart != 'granted') return null;
    } else if (_permissionText() != 'granted') {
      return null;
    }
    final registration = await _register();
    final options = JSObject()
      ..['userVisibleOnly'] = true.toJS
      ..['applicationServerKey'] = b64d(key).toJS;
    final manager = registration['pushManager'] as JSObject;
    final sub = await manager.callMethod<JSPromise<JSObject>>('subscribe'.toJS, options).toDart;
    return _registrationFrom(sub);
  }

  Future<JSObject> _register() async {
    final sw = _nav['serviceWorker'] as JSObject;
    final options = JSObject()..['scope'] = '/'.toJS;
    await sw.callMethod<JSPromise<JSObject>>('register'.toJS, '/sw.js'.toJS, options).toDart;
    return (sw['ready'] as JSPromise<JSObject>).toDart;
  }

  WebPushRegistration _registrationFrom(JSObject sub) {
    String key(String name) {
      final buffer = sub.callMethod<JSArrayBuffer>('getKey'.toJS, name.toJS).toDart;
      return b64e(buffer.asUint8List());
    }

    return WebPushRegistration(
      endpoint: (sub['endpoint'] as JSString).toDart,
      p256dh: key('p256dh'),
      auth: key('auth'),
    );
  }

  @override
  Future<void> unsubscribe() async {
    if (!supported) return;
    final sub = await _currentSubscription();
    if (sub == null) return;
    await sub.callMethod<JSPromise<JSBoolean>>('unsubscribe'.toJS).toDart;
  }

  Future<JSObject?> _currentSubscription() async {
    final sw = _nav['serviceWorker'] as JSObject;
    final registration = await sw.callMethod<JSPromise<JSObject?>>('getRegistration'.toJS).toDart;
    if (registration == null) return null;
    final manager = registration['pushManager'] as JSObject;
    return manager.callMethod<JSPromise<JSObject?>>('getSubscription'.toJS).toDart;
  }

  @override
  Stream<String> get onOpenChat => _opens.stream;

  @override
  Stream<PushRegistration> get onRefresh => const Stream.empty();

  /// Messages from the service worker: a notification was clicked for a chat.
  void _attachMessageListener() {
    if (!_nav.has('serviceWorker')) return;
    final sw = _nav['serviceWorker'] as JSObject;
    final listener = (JSObject event) {
      final data = event['data'];
      if (data == null || !data.isA<JSObject>()) return;
      final type = (data as JSObject)['type'];
      final chat = data['c'];
      if (type != null &&
          type.isA<JSString>() &&
          (type as JSString).toDart == 'open-chat' &&
          chat != null &&
          chat.isA<JSString>()) {
        final id = (chat as JSString).toDart;
        if (id.isNotEmpty) _opens.add(id);
      }
    }.toJS;
    sw.callMethod<JSAny?>('addEventListener'.toJS, 'message'.toJS, listener);
  }

  /// A link from a notification: `/?open=<chat id>`. Taken once, then removed from the address bar
  /// so a reload does not open the chat again.
  void _takeOpenQuery() {
    final id = Uri.base.queryParameters['open'];
    if (id == null || id.isEmpty) return;
    _opens.add(id);
    web.window.history.replaceState(null, '', '/');
  }
}
