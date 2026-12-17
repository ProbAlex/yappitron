// The LiveKit implementation of [CallMedia]. Frames are encrypted here with the call key (LiveKit
// frame encryption with one shared key per MLS epoch); the SFU only forwards opaque frames.
//
// Keys: [connect] installs the first key before joining. Later keys arrive through [installKey]
// (receive side, applied at once) and [useKeyIndex] (send side, applied by the caller after a
// grace period). Old key slots stay installed, so frames sent just before a switch still decode.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_background/flutter_background.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;

import '../ui/strings/calls.dart';
import 'call_media.dart';

class LiveKitCallMedia implements CallMedia {
  lk.Room? _room;
  lk.BaseKeyProvider? _keys;
  final _changes = StreamController<void>.broadcast();
  final _cancels = <lk.CancelListenFunc>[];
  final _decryptFailed = <String>{};
  CallMediaStatus _status = CallMediaStatus.idle;
  bool _closed = false;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  CallMediaStatus get status => _status;

  @override
  bool get anyDecryptFailure => _decryptFailed.isNotEmpty;

  void _notify() {
    if (!_closed) _changes.add(null);
  }

  @override
  Future<void> connect({required Uri url, required String token, required Uint8List key, required int keyIndex}) async {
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
    await _room?.localParticipant?.setCameraEnabled(on);
    _notify();
  }

  @override
  Future<bool> setScreenShare(bool on, {Future<String?> Function(List<({String id, String name})> sources)? pickScreen}) async {
    final local = _room?.localParticipant;
    if (local == null) return false;
    if (!on) {
      await local.setScreenShareEnabled(false);
      if (defaultTargetPlatform == TargetPlatform.android && FlutterBackground.isBackgroundExecutionEnabled) {
        await FlutterBackground.disableBackgroundExecution();
      }
      _notify();
      return false;
    }
    lk.ScreenShareCaptureOptions? options;
    if (defaultTargetPlatform == TargetPlatform.android) {
      // Android: the user consents to MediaProjection first, then a mediaProjection foreground
      // service starts, and only then is the screen track published (see android/ in docs/CALLS.md).
      if (!await rtc.Helper.requestCapturePermission()) return false;
      const config = FlutterBackgroundAndroidConfig(
        notificationTitle: CallText.androidShareTitle,
        notificationText: CallText.androidShareText,
        notificationImportance: AndroidNotificationImportance.normal,
        notificationIcon: AndroidResource(name: 'ic_launcher', defType: 'mipmap'),
      );
      if (!await FlutterBackground.initialize(androidConfig: config)) return false;
      if (!FlutterBackground.isBackgroundExecutionEnabled) {
        await FlutterBackground.enableBackgroundExecution();
      }
    }
    if (!kIsWeb) {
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
    await local.setScreenShareEnabled(true, screenShareCaptureOptions: options);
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
    final room = _room;
    _room = null;
    if (room != null) {
      await room.disconnect();
      await room.dispose();
    }
    _keys = null;
    await _changes.close();
  }
}
