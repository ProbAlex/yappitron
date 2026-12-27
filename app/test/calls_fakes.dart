// A call media layer that records what the call logic asks of it, for tests.

import 'dart:async';
import 'dart:typed_data';

import 'package:yappitron/src/calls/call_media.dart';

class FakeCallMedia implements CallMedia {
  /// Every call made on this media, in order: `install:<index>`, `use:<index>`, `mic:<bool>`.
  final List<String> log = [];
  final installed = <int, Uint8List>{};
  final _changes = StreamController<void>.broadcast();
  List<CallPeer> peerList = [];
  CallMediaStatus statusValue = CallMediaStatus.connected;
  bool failConnect = false;
  bool failMic = false;

  void emit() => _changes.add(null);

  @override
  Stream<void> get changes => _changes.stream;

  @override
  CallMediaStatus get status => statusValue;

  @override
  bool get anyDecryptFailure => false;

  @override
  List<CallPeer> get peers => peerList;

  bool? lastInitialSpeaker;

  @override
  Future<void> connect({
    required Uri url,
    required String token,
    required Uint8List key,
    required int keyIndex,
    bool initialSpeaker = false,
  }) async {
    lastInitialSpeaker = initialSpeaker;
    if (failConnect) throw StateError('no route to the server');
    installed[keyIndex] = key;
    log.add('connect:$keyIndex');
  }

  @override
  Future<void> installKey(Uint8List key, int index) async {
    installed[index] = key;
    log.add('install:$index');
  }

  @override
  Future<void> useKeyIndex(int index) async {
    log.add('use:$index');
  }

  @override
  Future<void> setMicrophone(bool on) async {
    if (failMic) throw StateError('permission denied');
    log.add('mic:$on');
  }

  @override
  Future<void> setCamera(bool on) async => log.add('camera:$on');

  bool canSwitchCameraValue = false;
  bool speakerphoneOn = false;

  @override
  bool get canSwitchCamera => canSwitchCameraValue;

  @override
  Future<void> setSpeakerphoneOn(bool on) async {
    speakerphoneOn = on;
    log.add('speaker:$on');
  }

  @override
  Future<void> switchCamera() async {
    log.add('switchCamera');
  }

  @override
  Future<bool> setScreenShare(bool on, {Future<String?> Function(List<({String id, String name})> sources)? pickScreen}) async {
    log.add('screen:$on');
    return on;
  }

  @override
  Future<void> close() async {
    log.add('close');
    statusValue = CallMediaStatus.disconnected;
    await _changes.close();
  }
}
