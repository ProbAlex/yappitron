// Direct iOS APNs push bridge (`tech.leafyserver.yappitron/apns_push`).
// Wraps UNUserNotificationCenter permission, APNs device token registration, notification tap
// routing, foreground active-conversation suppression, and badge clearing without Firebase.

import 'dart:async';

import 'package:flutter/services.dart';

import 'push_base.dart';

String _str(Object? v) => v is String ? v : '';
bool _bool(Object? v) => v is bool ? v : (v is num ? v != 0 : false);

PushPermission _parsePermission(Object? raw) {
  final value = raw is Map
      ? _str(raw['permission'] ?? raw['status'])
      : _str(raw);
  return switch (value) {
    'granted' || 'authorized' || 'provisional' || 'ephemeral' => PushPermission.granted,
    'denied' => PushPermission.denied,
    'prompt' || 'notDetermined' => PushPermission.prompt,
    _ => PushPermission.unavailable,
  };
}

ApnsRegistration? _parseToken(Object? raw) {
  if (raw is! Map) return null;
  final token = _str(raw['token']);
  if (token.isEmpty) return null;
  return ApnsRegistration(token: token, sandbox: _bool(raw['sandbox']));
}

class ApnsIosBridge {
  ApnsIosBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('tech.leafyserver.yappitron/apns_push');

  final MethodChannel _channel;
  bool _handlerInstalled = false;
  ApnsRegistration? _lastToken;

  /// Single-subscription so taps that arrive before the app listens are buffered.
  final _opens = StreamController<String>();
  final _tokenRefresh = StreamController<ApnsRegistration>.broadcast();

  ApnsRegistration? get lastToken => _lastToken;
  Stream<String> get openedChats => _opens.stream;
  Stream<ApnsRegistration> get tokenRefresh => _tokenRefresh.stream;

  bool _ensureHandler() {
    if (_handlerInstalled) return true;
    try {
      _channel.setMethodCallHandler(_handleNativeCall);
      _handlerInstalled = true;
      return true;
    } on AssertionError {
      // Pure-Dart tests run without a Flutter ServicesBinding / BinaryMessenger.
      return false;
    }
  }

  Future<Object?> _handleNativeCall(MethodCall call) async {
    final args = call.arguments is Map
        ? call.arguments as Map<Object?, Object?>
        : const <Object?, Object?>{};
    switch (call.method) {
      case 'onOpenChat':
        final chatId = call.arguments is String
            ? call.arguments as String
            : _str(args['conversationId'] ?? args['convId'] ?? args['c']);
        if (chatId.isNotEmpty && !_opens.isClosed) {
          _opens.add(chatId);
        }
      case 'onTokenRefresh' || 'onApnsToken' || 'onToken':
        final reg = _parseToken(args);
        if (reg != null) {
          _lastToken = reg;
          if (!_tokenRefresh.isClosed) _tokenRefresh.add(reg);
        }
    }
    return null;
  }

  /// Attaches the channel handler, caches any existing APNs token, and returns the conversation id
  /// from a cold-start notification tap (if any).
  Future<String?> init() async {
    if (!_ensureHandler()) return null;
    try {
      final raw = await _channel.invokeMethod<Object?>('init');
      if (raw is! Map) return null;
      final map = raw.cast<Object?, Object?>();
      final reg = _parseToken(map);
      if (reg != null) _lastToken = reg;
      final initial = _str(
        map['initialChat'] ?? map['openChat'] ?? map['conversationId'] ?? map['c'],
      );
      return initial.isEmpty ? null : initial;
    } on AssertionError {
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<PushPermission> permissionState() async {
    if (!_ensureHandler()) return PushPermission.unavailable;
    try {
      final raw = await _channel.invokeMethod<Object?>('permissionState');
      return _parsePermission(raw);
    } on AssertionError {
      return PushPermission.unavailable;
    } on MissingPluginException {
      return PushPermission.unavailable;
    } on PlatformException {
      return PushPermission.unavailable;
    }
  }

  Future<ApnsRegistration?> requestAndGetToken() async {
    if (!_ensureHandler()) return null;
    try {
      final raw = await _channel.invokeMethod<Object?>('requestAndGetToken');
      final reg = _parseToken(raw);
      if (reg != null) _lastToken = reg;
      return reg;
    } on AssertionError {
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> unregister() async {
    _lastToken = null;
    if (!_ensureHandler()) return;
    try {
      await _channel.invokeMethod<void>('unregister');
    } on AssertionError {
      // Pure-Dart test without Flutter binding.
    } on MissingPluginException {
      // No native handler in this environment.
    } on PlatformException {
      // Best effort.
    }
  }

  Future<void> setActiveConversation(String? id) async {
    if (!_ensureHandler()) return;
    try {
      await _channel.invokeMethod<void>('setActiveConversation', {
        'conversationId': id,
      });
    } on AssertionError {
      // Pure-Dart test without Flutter binding.
    } on MissingPluginException {
      // No native handler in this environment.
    } on PlatformException {
      // Best effort.
    }
  }

  Future<void> clearBadge() async {
    if (!_ensureHandler()) return;
    try {
      await _channel.invokeMethod<void>('clearBadge');
    } on AssertionError {
      // Pure-Dart test without Flutter binding.
    } on MissingPluginException {
      // No native handler in this environment.
    } on PlatformException {
      // Best effort.
    }
  }
}
