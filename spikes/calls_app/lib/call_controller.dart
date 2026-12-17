// Spike: one LiveKit room with E2EE (shared key, SFrame-style frame encryption).
// Deliberately small; the production version will get its key from the MLS exporter.

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart';

class CallController extends ChangeNotifier {
  Room? room;
  BaseKeyProvider? keyProvider;
  String status = 'idle';
  String? lastError;
  // latest E2EE state per "identity/sid", written by TrackE2EEStateEvent
  final Map<String, String> e2eeState = {};
  CancelListenFunc? _cancel;

  bool get connected => room != null && room!.connectionState == ConnectionState.connected;

  static Uint8List hexToBytes(String hex) {
    if (hex.length != 64) throw ArgumentError('key must be 32 bytes (64 hex chars)');
    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  /// Joins the room. [keyHex] is the 32-byte shared media key at index 0.
  Future<void> join(String url, String token, String keyHex) async {
    await leave();
    try {
      status = 'joining';
      notifyListeners();
      final kp = await BaseKeyProvider.create(sharedKey: true);
      await kp.setRawKey(hexToBytes(keyHex), keyIndex: 0);
      keyProvider = kp;
      final r = Room(
        roomOptions: RoomOptions(
          e2eeOptions: E2EEOptions(keyProvider: kp),
          adaptiveStream: false,
          dynacast: false,
          defaultCameraCaptureOptions: const CameraCaptureOptions(
            params: VideoParameters(dimensions: VideoDimensions(640, 360)),
          ),
          defaultScreenShareCaptureOptions: const ScreenShareCaptureOptions(
            params: VideoParameters(dimensions: VideoDimensions(1280, 720)),
          ),
        ),
      );
      room = r;
      _cancel = r.events.on<TrackE2EEStateEvent>((e) {
        e2eeState['${e.participant.identity}/${e.publication.sid}'] = e.state.name;
        notifyListeners();
      });
      r.addListener(notifyListeners);
      await r.connect(url, token);
      await r.setE2EEEnabled(true);
      status = 'connected';
    } catch (e) {
      lastError = '$e';
      status = 'error';
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  Future<void> leave() async {
    final r = room;
    room = null;
    _cancel?.call();
    _cancel = null;
    e2eeState.clear();
    if (r != null) {
      r.removeListener(notifyListeners);
      await r.disconnect();
      await r.dispose();
    }
    keyProvider = null;
    status = 'idle';
    notifyListeners();
  }

  LocalParticipant? get local => room?.localParticipant;

  Future<void> setCamera(bool on) async => local?.setCameraEnabled(on);
  Future<void> setMic(bool on) async => local?.setMicrophoneEnabled(on);
  /// Web: the browser picker (getDisplayMedia) decides the source.
  /// Linux/desktop: libwebrtc's desktop capturer needs an explicit source id, so pick the first screen.
  Future<void> setScreenShare(bool on) async {
    if (!on) {
      await local?.setScreenShareEnabled(false);
      return;
    }
    ScreenShareCaptureOptions? opts;
    if (!kIsWeb) {
      final sources = await rtc.desktopCapturer.getSources(types: [rtc.SourceType.Screen]);
      debugPrint('SCREEN_SOURCES ${sources.map((s) => '${s.id}:${s.name}').toList()}');
      if (sources.isEmpty) throw StateError('no screen sources from desktopCapturer');
      opts = ScreenShareCaptureOptions(sourceId: sources.first.id, maxFrameRate: 15);
    }
    await local?.setScreenShareEnabled(true, screenShareCaptureOptions: opts);
  }

  /// Installs [keyHex] at [index] on this client's key ring (receive side) and,
  /// if [switchSender], makes this client encrypt with that index from now on.
  /// Rotation order: every participant installs the new key first, then senders switch.
  Future<void> installKey(String keyHex, int index, {bool switchSender = false}) async {
    final kp = keyProvider;
    if (kp == null) throw StateError('not joined');
    await kp.setRawKey(hexToBytes(keyHex), keyIndex: index);
    if (switchSender) {
      await room?.e2eeManager?.setKeyIndex(index);
    }
  }

  /// Stats for the bridge: per remote track bytes and decoded frames plus E2EE state.
  Future<Map<String, dynamic>> stats() async {
    final r = room;
    if (r == null) return {'connected': false};
    final remote = <Map<String, dynamic>>[];
    for (final p in r.remoteParticipants.values) {
      for (final pub in p.trackPublications.values) {
        final t = pub.track;
        final entry = <String, dynamic>{
          'identity': p.identity,
          'kind': pub.kind.name,
          'source': pub.source.name,
          'sid': pub.sid,
          'subscribed': pub.subscribed,
          'muted': pub.muted,
          'e2ee': e2eeState['${p.identity}/${pub.sid}'],
        };
        if (t is RemoteVideoTrack) {
          final s = await t.getReceiverStats();
          entry['bytesReceived'] = s?.bytesReceived;
          entry['framesDecoded'] = s?.framesDecoded;
          entry['frameWidth'] = s?.frameWidth;
        } else if (t is RemoteAudioTrack) {
          final s = await t.getReceiverStats();
          entry['bytesReceived'] = s?.bytesReceived;
        }
        remote.add(entry);
      }
    }
    final localPubs = <Map<String, dynamic>>[];
    for (final pub in r.localParticipant?.trackPublications.values ?? <LocalTrackPublication>[]) {
      final entry = <String, dynamic>{'kind': pub.kind.name, 'source': pub.source.name, 'muted': pub.muted};
      final t = pub.track;
      if (t is LocalVideoTrack) {
        final ss = await t.getSenderStats();
        if (ss.isNotEmpty) {
          entry['bytesSent'] = ss.first.bytesSent;
          entry['framesSent'] = ss.first.framesSent;
        }
      }
      localPubs.add(entry);
    }
    return {
      'connected': r.connectionState == ConnectionState.connected,
      'e2eeEnabled': r.e2eeManager != null,
      'remoteParticipants': r.remoteParticipants.length,
      'remote': remote,
      'localPublications': localPubs,
    };
  }

  @override
  void dispose() {
    leave();
    super.dispose();
  }
}
