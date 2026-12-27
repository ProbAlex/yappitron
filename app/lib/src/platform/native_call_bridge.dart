// Dart bridge for `tech.leafyserver.yappitron/callkit` (implemented in Swift `YapCallKitManager`
// on iOS and Kotlin `MainActivity` + `YapCallService` on Android).
//
// Handles:
// - iOS PushKit VoIP token registration (`onVoipToken`)
// - Native CallKit / Android CallStyle incoming/outgoing/answer/end/mute coordination
// - iOS CallKit AVAudioSession activation/deactivation callbacks for LiveKit audio engine gating
// - Android MediaProjection foreground service toggle (`setScreenShare`) replacing flutter_background

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class NativeLaunchCall {
  const NativeLaunchCall({
    required this.uuid,
    required this.convId,
    required this.callId,
    required this.caller,
    required this.video,
    required this.action,
  });

  final String uuid;
  final String convId;
  final String callId;
  final String caller;
  final bool video;

  /// `'incoming'` or `'answer'`.
  final String action;

  static NativeLaunchCall? tryFromMap(Map<Object?, Object?>? map) {
    if (map == null) return null;
    final uuid = _str(map['uuid']);
    final convId = _str(map['convId']);
    final callId = _str(map['callId']);
    if (uuid.isEmpty || convId.isEmpty || callId.isEmpty) return null;
    return NativeLaunchCall(
      uuid: uuid,
      convId: convId,
      callId: callId,
      caller: _str(map['caller']),
      video: _bool(map['video']),
      action: _str(map['action']).isEmpty ? 'incoming' : _str(map['action']),
    );
  }
}

class NativeVoipToken {
  const NativeVoipToken({required this.token, required this.sandbox});
  final String token;
  final bool sandbox;
}

class NativeIncomingCallEvent {
  const NativeIncomingCallEvent({
    required this.uuid,
    required this.convId,
    required this.callId,
    required this.caller,
    required this.video,
  });

  final String uuid;
  final String convId;
  final String callId;
  final String caller;
  final bool video;
}

class NativeAnswerCallEvent {
  const NativeAnswerCallEvent({
    required this.uuid,
    required this.convId,
    required this.callId,
    required this.video,
  });

  final String uuid;
  final String convId;
  final String callId;
  final bool video;
}

class NativeEndCallEvent {
  const NativeEndCallEvent({
    required this.uuid,
    required this.convId,
    required this.callId,
  });

  final String uuid;
  final String convId;
  final String callId;
}

class NativeMuteChangedEvent {
  const NativeMuteChangedEvent({required this.uuid, required this.muted});
  final String uuid;
  final bool muted;
}

String _str(Object? v) => v is String ? v : '';
bool _bool(Object? v) => v is bool ? v : (v is num ? v != 0 : false);

class NativeCallBridge {
  NativeCallBridge({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('tech.leafyserver.yappitron/callkit');

  static final NativeCallBridge instance = NativeCallBridge();

  final MethodChannel _channel;
  bool _handlerInstalled = false;
  bool _callKitEnabled = false;
  bool _audioSessionActivated = false;

  final _voipTokens = StreamController<NativeVoipToken>.broadcast();
  final _incomingCalls = StreamController<NativeIncomingCallEvent>.broadcast();
  final _answerCalls = StreamController<NativeAnswerCallEvent>.broadcast();
  final _endCalls = StreamController<NativeEndCallEvent>.broadcast();
  final _muteChanges = StreamController<NativeMuteChangedEvent>.broadcast();
  final _audioActivated = StreamController<void>.broadcast();
  final _audioDeactivated = StreamController<void>.broadcast();

  /// Most recent PushKit VoIP token received on iOS, if any.
  NativeVoipToken? lastVoipToken;

  /// True when iOS CallKit is enabled by the native layer (false on Android, web, desktop,
  /// and China Mainland iOS locales where CallKit is unavailable).
  bool get callKitEnabled => _callKitEnabled;

  /// True when iOS CallKit has activated its AVAudioSession (including before Dart attached
  /// when answering a PushKit call from a terminated state).
  bool get audioSessionActivated => _audioSessionActivated;

  /// True on iOS and Android where the native CallKit/Telecom bridge is registered.
  bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  Stream<NativeVoipToken> get onVoipToken => _voipTokens.stream;
  Stream<NativeIncomingCallEvent> get onIncomingCall => _incomingCalls.stream;
  Stream<NativeAnswerCallEvent> get onAnswerCall => _answerCalls.stream;
  Stream<NativeEndCallEvent> get onEndCall => _endCalls.stream;
  Stream<NativeMuteChangedEvent> get onMuteChanged => _muteChanges.stream;
  Stream<void> get onAudioSessionActivated => _audioActivated.stream;
  Stream<void> get onAudioSessionDeactivated => _audioDeactivated.stream;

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
    final args = call.arguments is Map ? call.arguments as Map<Object?, Object?> : const <Object?, Object?>{};
    switch (call.method) {
      case 'onVoipToken':
        final token = _str(args['token']);
        if (token.isNotEmpty) {
          final event = NativeVoipToken(token: token, sandbox: _bool(args['sandbox']));
          lastVoipToken = event;
          if (!_voipTokens.isClosed) _voipTokens.add(event);
        }
      case 'onIncomingCall':
        final uuid = _str(args['uuid']);
        final convId = _str(args['convId']);
        final callId = _str(args['callId']);
        if (uuid.isNotEmpty && convId.isNotEmpty && callId.isNotEmpty && !_incomingCalls.isClosed) {
          _incomingCalls.add(
            NativeIncomingCallEvent(
              uuid: uuid,
              convId: convId,
              callId: callId,
              caller: _str(args['caller']),
              video: _bool(args['video']),
            ),
          );
        }
      case 'onAnswerCall':
        final uuid = _str(args['uuid']);
        final convId = _str(args['convId']);
        final callId = _str(args['callId']);
        if (uuid.isNotEmpty && convId.isNotEmpty && callId.isNotEmpty && !_answerCalls.isClosed) {
          _answerCalls.add(
            NativeAnswerCallEvent(
              uuid: uuid,
              convId: convId,
              callId: callId,
              video: _bool(args['video']),
            ),
          );
        }
      case 'onEndCall':
        final uuid = _str(args['uuid']);
        if (!_endCalls.isClosed) {
          _endCalls.add(
            NativeEndCallEvent(
              uuid: uuid,
              convId: _str(args['convId']),
              callId: _str(args['callId']),
            ),
          );
        }
      case 'onMuteChanged':
        final uuid = _str(args['uuid']);
        if (!_muteChanges.isClosed) {
          _muteChanges.add(NativeMuteChangedEvent(uuid: uuid, muted: _bool(args['muted'])));
        }
      case 'onAudioSessionActivated':
        _audioSessionActivated = true;
        if (!_audioActivated.isClosed) _audioActivated.add(null);
      case 'onAudioSessionDeactivated':
        _audioSessionActivated = false;
        if (!_audioDeactivated.isClosed) _audioDeactivated.add(null);
    }
    return null;
  }

  /// Attaches the method call handler and asks native for CallKit capabilities, audio-session
  /// state, and any call action that launched the app.
  Future<NativeLaunchCall?> init() async {
    if (!isSupported || !_ensureHandler()) return null;
    _callKitEnabled = defaultTargetPlatform == TargetPlatform.iOS;
    try {
      final raw = await _channel.invokeMethod<Object?>('init');
      if (raw is! Map) return null;
      final map = raw.cast<Object?, Object?>();
      if (map.containsKey('callKitEnabled')) {
        _callKitEnabled = _bool(map['callKitEnabled']);
      }
      if (map.containsKey('audioSessionActivated')) {
        _audioSessionActivated = _bool(map['audioSessionActivated']);
      }
      final voipToken = _str(map['voipToken']);
      if (voipToken.isNotEmpty) {
        final event = NativeVoipToken(
          token: voipToken,
          sandbox: _bool(map['voipSandbox']),
        );
        lastVoipToken = event;
        if (!_voipTokens.isClosed) _voipTokens.add(event);
      }
      final nested = map['launchCall'] ?? map['pendingCall'] ?? map['launch'];
      if (nested is Map) {
        return NativeLaunchCall.tryFromMap(nested.cast<Object?, Object?>());
      }
      return NativeLaunchCall.tryFromMap(map);
    } on AssertionError {
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> reportOutgoingCall({
    required String uuid,
    required String convId,
    required String callId,
    required String handle,
    required bool video,
  }) async {
    if (!isSupported || !_ensureHandler()) return;
    try {
      await _channel.invokeMethod<void>('reportOutgoingCall', {
        'uuid': uuid,
        'convId': convId,
        'callId': callId,
        'handle': handle,
        'video': video,
      });
    } on AssertionError {
      // Pure-Dart test without Flutter binding.
    } on MissingPluginException {
      // No native handler in this environment.
    } on PlatformException {
      // Best effort.
    }
  }

  Future<void> _invokeBestEffort(String method, [Map<String, Object?>? args]) async {
    if (!isSupported || !_ensureHandler()) return;
    try {
      await _channel.invokeMethod<void>(method, args);
    } on AssertionError {
      // Pure-Dart test without Flutter binding.
    } on MissingPluginException {
      // No native handler registered in this build/test environment.
    } on PlatformException {
      // Best effort: OS call controller may have already cleaned up the call.
    }
  }

  Future<void> reportIncomingCallAnswered({
    required String uuid,
    required String convId,
    required String callId,
    required String caller,
    required bool video,
  }) async {
    if (!isSupported || !_ensureHandler()) return;
    await _invokeBestEffort('reportIncomingCallAnswered', {
      'uuid': uuid,
      'convId': convId,
      'callId': callId,
      'caller': caller,
      'video': video,
    });
  }

  Future<void> reportCallConnected({required String uuid}) =>
      _invokeBestEffort('reportCallConnected', {'uuid': uuid});

  Future<void> reportCallEnded({required String uuid, String reason = 'localEnded'}) =>
      _invokeBestEffort('reportCallEnded', {'uuid': uuid, 'reason': reason});

  Future<void> setMuted({required String uuid, required bool muted}) =>
      _invokeBestEffort('setMuted', {'uuid': uuid, 'muted': muted});

  /// Toggles Android's MediaProjection foreground service for screen sharing.
  Future<void> setScreenShare({required bool active}) =>
      _invokeBestEffort('setScreenShare', {'active': active});

  Future<void> dismissIncomingCall({required String uuid}) =>
      _invokeBestEffort('dismissIncomingCall', {'uuid': uuid});
}
