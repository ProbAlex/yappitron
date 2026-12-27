// Calls: the models the app state and the UI share. Logic is in app_state_calls.dart.

import 'dart:async';
import 'dart:typed_data';

import '../calls/call_media.dart';
import '../platform/native_call_bridge.dart';

/// Where a call stands, as the UI shows it.
enum CallState { connecting, connected, ended, failed }

/// Why a call failed or ended badly (the UI turns this into plain words).
enum CallFailure { none, disabled, noMicrophone, connect, removed, unknown }

/// One call this device is in. At most one at a time.
class CallSession {
  CallSession({
    required this.conversationId,
    required this.callId,
    required this.callIdBytes,
    required this.groupId,
    required this.startedByMe,
    required this.media,
    this.video = false,
    this.speakerphone = false,
    this.nativeUuid,
  });

  final String conversationId;

  /// base64url call id, as the ring and the server know it.
  final String callId;
  final Uint8List callIdBytes;

  /// The conversation's MLS group id (its UUID bytes).
  final Uint8List groupId;
  final bool startedByMe;
  final CallMedia media;

  /// Whether this call was started or joined as a video call.
  final bool video;

  /// Native CallKit / Android CallService UUID tracking this call, if reported to the OS.
  String? nativeUuid;

  /// Whether the call screen is shown (false: minimised to a small bar).
  bool screenOpen = true;

  CallState state = CallState.connecting;
  CallFailure failure = CallFailure.none;

  /// Reconnecting (the media layer retries on its own).
  bool reconnecting = false;

  /// A non-fatal problem (for example no microphone permission) shown on the call screen.
  CallFailure? notice;

  bool mic = false;
  bool camera = false;
  bool screen = false;

  /// Set when the user explicitly mutes their mic or turns off their camera so automatic
  /// lock-screen/foreground recovery does not re-enable them unexpectedly.
  bool userMutedMic = false;
  bool userDisabledCamera = false;

  /// Whether audio is currently routed to the loudspeaker (mobile).
  bool speakerphone;

  /// True while the camera is active on a device with front/back cameras.
  bool get canFlipCamera => camera && media.canSwitchCamera;

  /// True once at least one remote peer has been observed in the room.
  bool everHadRemotePeer = false;

  /// The MLS epoch whose key is installed for receiving (newest), and the one this device sends with.
  int? installedEpoch;
  int? sendEpoch;

  StreamSubscription<void>? mediaSub;
  Timer? switchTimer;

  /// The media layer has been disposed (guards leave/dispose/join races).
  bool mediaClosed = false;

  /// Serialises rapid media toggles so two taps cannot overwrite each other.
  Future<void> micQueue = Future.value();
  Future<void> cameraQueue = Future.value();
  Future<void> screenQueue = Future.value();
  Future<void> speakerQueue = Future.value();
  Future<void> cameraFlipQueue = Future.value();

  /// The last media snapshot the UI was told about, and whether a rebuild is queued.
  String? mediaSignature;
  bool mediaNotifyQueued = false;

  bool get live => state == CallState.connecting || state == CallState.connected;
}

/// A ring for a call that started in a chat (a control message), shown until dismissed or stale.
class IncomingCall {
  IncomingCall({required this.callId, required this.from, required this.at, this.video = false, this.nativeUuid});
  final String callId;

  /// Username of the person who started the call.
  final String from;

  /// When the start message was written (its timestamp, not the arrival time).
  final DateTime at;

  /// Whether the incoming call was announced as a video call.
  final bool video;

  /// Native CallKit / Android incoming-call UUID if triggered by OS push.
  final String? nativeUuid;
}

/// A call known to be going on in a chat, from a control message or an active-call lookup.
class OngoingCall {
  OngoingCall({required this.callId, required this.updatedAt, this.startedBy});
  final String callId;

  /// When this device last saw the call active or heard from it.
  DateTime updatedAt;

  /// Username that started the call, when known from a start message.
  String? startedBy;
}

/// Call state held by [YapApp] (one holder so the app state needs one field).
class CallsState {
  /// null until `/calls/config` has answered; then whether this server runs calls.
  bool? enabled;
  int maxParticipants = 10;

  CallSession? session;

  /// A call that ended because it failed or was lost; the call screen shows why until dismissed.
  CallSession? failed;

  /// callId -> (device id -> username), learned from `hello` control messages. Device ids are
  /// what LiveKit knows; usernames come from MLS, which authenticates the sender.
  final Map<String, Map<String, String>> namesByCall = {};

  /// conversation id -> the call known to be going on in it.
  final Map<String, OngoingCall> ongoingByChat = {};

  /// Short grace window after leaving a call where remote peers were still connected, so a
  /// transient empty `ListRooms` answer (while the SFU flushes room stats) does not wipe
  /// [ongoingByChat] immediately.
  final Map<String, DateTime> ongoingGraceUntil = {};

  /// Chats whose last active-call lookup failed (502 or network): a known ongoing call is kept,
  /// and a start without one is refused instead of creating a second room.
  final Set<String> activeCallLookupFailed = {};

  /// When each chat's active call was last checked, for the lookup throttle.
  final Map<String, DateTime> activeCallCheckedAt = {};

  /// How long a successful or attempted lookup is reused before asking the server again.
  Duration activeCallRefresh = const Duration(seconds: 5);

  /// Builds the media layer. Tests replace it with a fake.
  CallMedia Function()? mediaFactory;

  /// Native iOS CallKit/PushKit + Android CallStyle/FGS bridge. Tests can inject a mock.
  NativeCallBridge nativeBridge = NativeCallBridge.instance;
  bool nativeListening = false;
  bool nativeAudioActivated = false;
  bool callKitModeActive = false;
  NativeLaunchCall? pendingNativeCall;
  final List<StreamSubscription<dynamic>> nativeSubs = [];

  /// Whether `/calls/config` is being fetched, and the retry backoff state.
  bool loadingCallsConfig = false;
  int callsConfigFailures = 0;
  DateTime? callsConfigAttemptedAt;

  /// Base and maximum wait between retries when `/calls/config` could not be reached.
  Duration callsConfigRetryBase = const Duration(seconds: 2);
  Duration callsConfigRetryMax = const Duration(seconds: 60);

  /// Per-conversation active-call lookup generation; stale responses are ignored.
  final Map<String, int> activeCallLookupGeneration = {};

  /// How long after a key change the sender keeps the old key before switching.
  Duration keySwitchGrace = const Duration(seconds: 2);

  /// Serialises key work so rotations apply in order.
  Future<void> keyQueue = Future.value();

  /// Each conversation's ring expires after a minute, whatever else happens.
  final Map<String, Timer> ringTimers = {};
}
