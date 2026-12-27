// The media side of a call, behind an interface so the call logic is testable without LiveKit.
// The only implementation that talks to a server is LiveKitCallMedia (livekit_media.dart).

import 'dart:async';
import 'dart:typed_data';

import 'package:livekit_client/livekit_client.dart' as lk;

/// One person in the call (this device included). The identity is the device id the server
/// issued for the token; names are resolved by the call state, never shown from this value.
class CallPeer {
  CallPeer({
    required this.identity,
    required this.isLocal,
    this.micOn = false,
    this.camera,
    this.screen,
    this.speaking = false,
    this.decryptFailed = false,
  });

  final String identity;
  final bool isLocal;
  final bool micOn;

  /// The camera track, when on.
  final lk.VideoTrack? camera;

  /// The shared screen, when on.
  final lk.VideoTrack? screen;
  final bool speaking;

  /// True when this peer's media cannot be decrypted with the keys this device holds.
  final bool decryptFailed;

  bool get cameraOn => camera != null;
  bool get screenOn => screen != null;
}

/// Where a call's media stands, as the UI describes it.
enum CallMediaStatus { idle, connecting, connected, reconnecting, disconnected }

abstract interface class CallMedia {
  /// Connects to [url] with [token]. [key] is installed at [keyIndex] before the first frame.
  /// [initialSpeaker] sets the preferred speakerphone route before connecting (without forcing
  /// over Bluetooth/headsets).
  Future<void> connect({
    required Uri url,
    required String token,
    required Uint8List key,
    required int keyIndex,
    bool initialSpeaker = false,
  });

  /// Makes [key] decodable under [index] (receive side). Keys already installed stay installed.
  Future<void> installKey(Uint8List key, int index);

  /// Encrypts everything sent from now on with the key at [index] (send side).
  Future<void> useKeyIndex(int index);

  Future<void> setMicrophone(bool on);
  Future<void> setCamera(bool on);

  /// Routes call audio to the loudspeaker (true) or earpiece (false) on phones.
  Future<void> setSpeakerphoneOn(bool on);

  /// Flips between front and back cameras on phones while the camera is active.
  Future<void> switchCamera();

  /// True on platforms that have switchable front/back cameras.
  bool get canSwitchCamera;

  /// [pickScreen] is asked on desktop when more than one screen can be shared; it returns the
  /// chosen source id, or null to cancel. Resolves to whether the screen is shared afterwards.
  Future<bool> setScreenShare(bool on, {Future<String?> Function(List<({String id, String name})> sources)? pickScreen});

  /// Everyone in the call, this device first.
  List<CallPeer> get peers;

  CallMediaStatus get status;

  /// Fires whenever [peers] or [status] may have changed.
  Stream<void> get changes;

  /// Frames from someone could not be decrypted (a key is missing or wrong). Sampled, not exact.
  bool get anyDecryptFailure;

  Future<void> close();
}
