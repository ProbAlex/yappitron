// The LiveKit implementation of [CallMedia]. Frames are encrypted here with the call key (LiveKit
// frame encryption with one shared key per MLS epoch); the SFU only forwards opaque frames.
//
// Keys: [connect] installs the first key before joining. Later keys arrive through [installKey]
// (receive side, applied at once) and [useKeyIndex] (send side, applied by the caller after a
// grace period). Old key slots stay installed, so frames sent just before a switch still decode.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;

import '../audio/wakelock_guard.dart';
import '../platform/native_call_bridge.dart';
import 'call_media.dart';

class LiveKitCallMedia implements CallMedia {
  lk.Room? _room;
  lk.BaseKeyProvider? _keys;
  final _changes = StreamController<void>.broadcast();
  final _cancels = <lk.CancelListenFunc>[];
  final _decryptFailed = <String>{};
  CallMediaStatus _status = CallMediaStatus.idle;
  bool _closed = false;
  bool _screenShareFgsActive = false;
  bool _wakelockHeld = false;
  lk.CameraPosition _cameraPosition = lk.CameraPosition.front;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  CallMediaStatus get status => _status;

  @override
  bool get anyDecryptFailure => _decryptFailed.isNotEmpty;

  @override
  bool get canSwitchCamera =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  void _notify() {
    if (!_closed) _changes.add(null);
  }

  Future<void> _setWakelock(bool enable) async {
    if (enable == _wakelockHeld) return;
    _wakelockHeld = enable;
    if (enable) {
      await WakelockGuard.acquire();
    } else {
      await WakelockGuard.release();
    }
  }

  static Future<void>? _lkInitialized;

  static Future<void> _ensureLiveKitInitialized() {
    if (kIsWeb) return Future.value();
    return _lkInitialized ??= () async {
      try {
        await lk.LiveKitClient.initialize();
      } catch (_) {
        _lkInitialized = null;
      }
    }();
  }

  static Future<void> _setEngineAvailable() async {
    try {
      // ignore: experimental_member_use
      await lk.AudioManager.instance.setEngineAvailability(
        // ignore: experimental_member_use
        lk.AudioEngineAvailability.defaultAvailability,
      );
    } catch (_) {
      // If microphone permission is not yet granted (e.g. first-time Lock Screen answer),
      // still enable output playout so remote audio is heard immediately.
      try {
        // ignore: experimental_member_use
        await lk.AudioManager.instance.setEngineAvailability(
          // ignore: experimental_member_use
          const lk.AudioEngineAvailability(
            isInputAvailable: false,
            isOutputAvailable: true,
          ),
        );
      } catch (_) {}
    }
  }

  /// Coordinates iOS CallKit audio session activation with LiveKit's WebRTC audio engine.
  static Future<void> prepareForCallKit({required bool alreadyActivated}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    await _ensureLiveKitInitialized();
    try {
      // ignore: experimental_member_use
      await lk.AudioManager.instance.setAudioSessionManagementMode(
        // ignore: experimental_member_use
        lk.AudioSessionManagementMode.externalCallSystem,
      );
    } catch (_) {}
    if (alreadyActivated) {
      await _setEngineAvailable();
    } else {
      try {
        // ignore: experimental_member_use
        await lk.AudioManager.instance.setEngineAvailability(
          // ignore: experimental_member_use
          lk.AudioEngineAvailability.none,
        );
      } catch (_) {}
    }
  }

  /// Test hook: observes `setExternalAudioActive` calls on any platform.
  @visibleForTesting
  static void Function(bool active)? debugOnExternalAudioActive;

  /// Called when CallKit fires `onAudioSessionActivated` / `onAudioSessionDeactivated`.
  static Future<void> setExternalAudioActive(bool active) async {
    debugOnExternalAudioActive?.call(active);
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    await _ensureLiveKitInitialized();
    if (active) {
      await _setEngineAvailable();
    } else {
      try {
        // ignore: experimental_member_use
        await lk.AudioManager.instance.setEngineAvailability(
          // ignore: experimental_member_use
          lk.AudioEngineAvailability.none,
        );
      } catch (_) {}
    }
  }

  /// Hands audio session management back to LiveKit after a CallKit call ends.
  static Future<void> releaseCallKitAudio() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    await _ensureLiveKitInitialized();
    await _setEngineAvailable();
    try {
      // ignore: experimental_member_use
      await lk.AudioManager.instance.setAudioSessionManagementMode(
        // ignore: experimental_member_use
        lk.AudioSessionManagementMode.automatic,
      );
    } catch (_) {}
  }

  @override
  Future<void> connect({
    required Uri url,
    required String token,
    required Uint8List key,
    required int keyIndex,
    bool initialSpeaker = false,
  }) async {
    await _ensureLiveKitInitialized();
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS)) {
      try {
        await lk.AudioManager.instance.setSpeakerOutputPreferred(
          initialSpeaker,
          force: false,
        );
      } catch (_) {}
    }
    _status = CallMediaStatus.connecting;
    final kp = await lk.BaseKeyProvider.create(sharedKey: true);
    await kp.setRawKey(key, keyIndex: keyIndex);
    _keys = kp;
    final room = lk.Room(
      roomOptions: lk.RoomOptions(
        e2eeOptions: lk.E2EEOptions(keyProvider: kp),
        adaptiveStream: false,
        dynacast: false,
        defaultCameraCaptureOptions: const lk.CameraCaptureOptions(
          params: lk.VideoParameters(dimensions: lk.VideoDimensions(640, 360)),
        ),
        defaultScreenShareCaptureOptions: const lk.ScreenShareCaptureOptions(
          params: lk.VideoParameters(dimensions: lk.VideoDimensions(1280, 720)),
        ),
      ),
    );
    _room = room;
    _listen(room);
    await room.connect(url.toString(), token);
    await room.setE2EEEnabled(true);
    unawaited(_setWakelock(true));
    _status = CallMediaStatus.connected;
    _notify();
  }

  void _listen(lk.Room room) {
    room.addListener(() {
      _status = switch (room.connectionState) {
        lk.ConnectionState.connected => CallMediaStatus.connected,
        lk.ConnectionState.reconnecting => CallMediaStatus.reconnecting,
        lk.ConnectionState.connecting => CallMediaStatus.connecting,
        lk.ConnectionState.disconnected => CallMediaStatus.disconnected,
      };
      _notify();
    });
    _cancels.add(room.events.on<lk.TrackE2EEStateEvent>((e) {
      final failed = e.state == lk.E2EEState.kDecryptionFailed || e.state == lk.E2EEState.kMissingKey;
      if (failed) {
        _decryptFailed.add(e.participant.identity);
      } else {
        _decryptFailed.remove(e.participant.identity);
      }
      _notify();
    }));
    _cancels.add(room.events.on<lk.ParticipantDisconnectedEvent>((e) {
      _decryptFailed.remove(e.participant.identity);
      _notify();
    }));
    _cancels.add(room.events.on<lk.ActiveSpeakersChangedEvent>((_) => _notify()));
    _cancels.add(room.events.on<lk.ParticipantConnectedEvent>((_) => _notify()));
    _cancels.add(room.events.on<lk.TrackSubscribedEvent>((_) => _notify()));
    _cancels.add(room.events.on<lk.TrackUnsubscribedEvent>((_) => _notify()));
    _cancels.add(room.events.on<lk.TrackPublishedEvent>((_) => _notify()));
    _cancels.add(room.events.on<lk.TrackUnpublishedEvent>((_) => _notify()));
    _cancels.add(room.events.on<lk.TrackMutedEvent>((_) => _notify()));
    _cancels.add(room.events.on<lk.TrackUnmutedEvent>((_) => _notify()));
    _cancels.add(room.events.on<lk.LocalTrackPublishedEvent>((_) => _notify()));
    _cancels.add(room.events.on<lk.LocalTrackUnpublishedEvent>((_) => _notify()));
  }

  @override
  Future<void> installKey(Uint8List key, int index) async {
    final kp = _keys;
    if (kp == null) throw StateError('not connected');
    await kp.setRawKey(key, keyIndex: index);
  }

  @override
  Future<void> useKeyIndex(int index) async {
    await _room?.e2eeManager?.setKeyIndex(index);
  }

  @override
  Future<void> setMicrophone(bool on) async {
    await _room?.localParticipant?.setMicrophoneEnabled(on);
    _notify();
  }

  @override
  Future<void> setCamera(bool on) async {
    await _room?.localParticipant?.setCameraEnabled(
      on,
      cameraCaptureOptions: lk.CameraCaptureOptions(
        cameraPosition: _cameraPosition,
        params: const lk.VideoParameters(dimensions: lk.VideoDimensions(640, 360)),
      ),
    );
    _notify();
  }

  @override
  Future<void> setSpeakerphoneOn(bool on) async {
    if (kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    await lk.AudioManager.instance.setSpeakerOutputPreferred(on, force: on);
    _notify();
  }

  @override
  Future<void> switchCamera() async {
    if (!canSwitchCamera) return;
    final local = _room?.localParticipant;
    if (local == null) return;
    lk.LocalVideoTrack? cameraTrack;
    for (final pub in local.videoTrackPublications) {
      if (pub.source == lk.TrackSource.camera && pub.track is lk.LocalVideoTrack) {
        cameraTrack = pub.track as lk.LocalVideoTrack;
        break;
      }
    }
    if (cameraTrack == null) return;
    final next = _cameraPosition.switched();
    await cameraTrack.setCameraPosition(next);
    _cameraPosition = next;
    _notify();
  }

  bool get _isDesktopNative =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux);

  Future<void> _stopAndroidScreenShareFgs() async {
    if (!_screenShareFgsActive) return;
    _screenShareFgsActive = false;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      await NativeCallBridge.instance.setScreenShare(active: false);
    }
  }

  @override
  Future<bool> setScreenShare(
    bool on, {
    Future<String?> Function(List<({String id, String name})> sources)? pickScreen,
  }) async {
    final local = _room?.localParticipant;
    if (local == null) return false;
    if (!on) {
      try {
        await local.setScreenShareEnabled(false);
      } finally {
        await _stopAndroidScreenShareFgs();
      }
      _notify();
      return false;
    }
    lk.ScreenShareCaptureOptions? options;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      // Android: consent to MediaProjection first, elevate YapCallService with mediaProjection FGS
      // via `tech.leafyserver.yappitron/callkit`, then publish the screen track.
      if (!await rtc.Helper.requestCapturePermission()) return false;
      await NativeCallBridge.instance.setScreenShare(active: true);
      _screenShareFgsActive = true;
      options = const lk.ScreenShareCaptureOptions(maxFrameRate: 15);
    } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      // iOS: ReplayKit Broadcast Extension.
      options = const lk.ScreenShareCaptureOptions(
        useiOSBroadcastExtension: true,
        maxFrameRate: 15,
      );
    } else if (_isDesktopNative) {
      // Desktop: libwebrtc needs the source picked explicitly (the browser shows its own picker).
      final sources = await rtc.desktopCapturer.getSources(types: [rtc.SourceType.Screen]);
      if (sources.isEmpty) throw StateError('no screen to share');
      String? id = sources.first.id;
      if (sources.length > 1 && pickScreen != null) {
        id = await pickScreen([for (final s in sources) (id: s.id, name: s.name)]);
        if (id == null) return false;
      }
      options = lk.ScreenShareCaptureOptions(sourceId: id, maxFrameRate: 15);
    }
    try {
      await local.setScreenShareEnabled(true, screenShareCaptureOptions: options);
    } catch (_) {
      await _stopAndroidScreenShareFgs();
      rethrow;
    }
    _notify();
    return true;
  }

  @override
  List<CallPeer> get peers {
    final room = _room;
    if (room == null) return const [];
    final out = <CallPeer>[];
    final local = room.localParticipant;
    if (local != null) out.add(_peer(local, isLocal: true));
    for (final p in room.remoteParticipants.values) {
      out.add(_peer(p, isLocal: false));
    }
    return out;
  }

  CallPeer _peer(lk.Participant p, {required bool isLocal}) {
    lk.VideoTrack? camera;
    lk.VideoTrack? screen;
    var micOn = false;
    for (final pub in p.trackPublications.values) {
      final t = pub.track;
      switch (pub.source) {
        case lk.TrackSource.camera:
          if (t is lk.VideoTrack && !pub.muted) camera = t;
        case lk.TrackSource.screenShareVideo:
          if (t is lk.VideoTrack && !pub.muted) screen = t;
        case lk.TrackSource.microphone:
          micOn = !pub.muted;
        default:
          break;
      }
    }
    return CallPeer(
      identity: p.identity,
      isLocal: isLocal,
      micOn: micOn,
      camera: camera,
      screen: screen,
      speaking: p.isSpeaking,
      decryptFailed: !isLocal && _decryptFailed.contains(p.identity),
    );
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _status = CallMediaStatus.disconnected;
    for (final c in _cancels) {
      c();
    }
    _cancels.clear();
    await _stopAndroidScreenShareFgs();
    await _setWakelock(false);
    final room = _room;
    _room = null;
    if (room != null) {
      await room.disconnect();
      await room.dispose();
    }
    final keys = _keys;
    _keys = null;
    if (keys != null) {
      try {
        await keys.keyProvider.dispose();
      } catch (_) {}
    }
    await _changes.close();
  }
}
