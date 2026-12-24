// The app's brain: authentication, the device and its encryption state, conversations, the
// realtime connection, live typing, and multiple devices per account. UI listens to it as a
// ChangeNotifier.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../api/realtime.dart';
import '../calls/call_keys.dart';
import '../calls/call_media.dart';
import '../audio/voice_limits.dart';
import '../audio/voice_recorder.dart';
import '../audio/message_sounds.dart';
import '../calls/livekit_media.dart';
import '../core/codec.dart';
import '../core/yap_core.dart';
import '../data/local_store.dart';
import '../push/push_registrar.dart';
import '../ui/strings/calls.dart';
import '../ui/strings/media.dart';

import '../ui/strings/chat.dart';
import '../ui/strings/settings.dart';
import '../ui/strings/timer.dart';
import '../ui/strings/voice.dart';
import 'attachment_failure.dart';
import 'diagnostics.dart';
import 'ids.dart';
import 'image_size.dart';
import 'links.dart';
import 'message_controls.dart';
import 'models.dart';
import 'photo_encoder.dart';
import 'photo_plan.dart';
import 'photo_prepare.dart';
import 'receipt_policy.dart';
import 'recovery_key.dart';
import 'call_session.dart';
import 'settings.dart';
import '../ui/strings/groups.dart';
import 'settings_device.dart';

part 'app_state_session.dart';
part 'app_state_linking.dart';
part 'app_state_sync.dart';
part 'app_state_archive.dart';
part 'app_state_expiry.dart';
part 'app_state_typing.dart';
part 'app_state_control.dart';
part 'app_state_conversations.dart';
part 'app_state_messaging.dart';
part 'app_state_calls.dart';
part 'app_state_groups.dart';
part 'app_state_settings.dart';
part 'app_state_receipts.dart';
part 'app_state_voice.dart';
part 'app_state_lookup.dart';
part 'app_state_chat_actions.dart';
part 'app_state_blocking.dart';
part 'app_state_message_actions.dart';
part 'app_state_push.dart';
part 'app_state_message_hide.dart';

/// Largest file that can be sent (the server enforces its own limit too).
const maxAttachmentBytes = 100 * 1024 * 1024;
const maxAttachmentsPerMessage = 10;

/// A file the person picked to send.
class OutgoingFile {
  OutgoingFile({required this.name, required this.mime, required this.bytes, this.width, this.height});
  final String name;
  final String mime;
  final Uint8List bytes;
  final int? width;
  final int? height;
}

enum Phase {
  booting,
  signedOut,

  /// Signed in, but this device cannot read anything yet: it is waiting for another of the
  /// account's devices to approve it, or needs the recovery key to get the history key.
  awaitingApproval,
  signedIn,
}

enum DeviceState { approved, pending }

/// A device of this account that asked to be let in.
class PendingLink {
  PendingLink({required this.id, required this.name, required this.linkPub});
  final String id;
  final String name;
  final Uint8List linkPub;
}

/// What the approving person checks before allowing a new device: the code on this screen must
/// equal the code on the new device's screen.
class ApprovalPreview {
  ApprovalPreview({required this.link, required this.keyPackage, required this.signer, required this.fingerprint});
  final PendingLink link;
  final Uint8List keyPackage;
  final Uint8List signer;
  final String fingerprint;
}

/// How many unused key packages the server should hold for this device.
const _minKeyPackages = 5;
const _newKeyPackages = 20;
const _typingBatch = Duration(milliseconds: 200);
const _typingExpiry = Duration(seconds: 6);
// Incoming preview frames can arrive many times a second; the UI needs at most about ten a second.
const _typingNotifyGap = Duration(milliseconds: 90);
const _indicatorRefresh = Duration(seconds: 3);
const _approvalPoll = Duration(seconds: 3);
const _recoveryAuthLabel = 'yappitron recovery auth v1';

class YapApp extends ChangeNotifier {
  YapApp({required this.core, required this.store, required String serverUrl, this.deviceLabel = 'This device'})
      : api = ApiClient(serverUrl),
        _serverUrl = serverUrl {
    _rootKey = _currentRootKey();
  }

  final YapCore core;
  final LocalStore store;

  /// Called with errors raised while processing background events (incoming messages,
  /// welcomes, sync). They never reach the UI, so tests and diagnostics hook in here.
  void Function(Object error, StackTrace stack)? onBackgroundError;
  final String deviceLabel;
  ApiClient api;
  String _serverUrl;

  /// Answers to exact-name lookups (see app_state_lookup.dart), keyed by kind and name.
  final _lookupCache = <String, _LookupAnswer>{};

  /// The clock the lookup cache reads. Tests replace it to check the one-minute expiry.
  @visibleForTesting
  DateTime Function() lookupClock = DateTime.now;

  Phase phase = Phase.booting;
  String? username;
  RealtimeStatus link = RealtimeStatus.offline;

  /// Shown on the sign-in screen (for example "This device was removed from your account").
  String? notice;

  /// Set once, right after the account's first device is created. The UI must show it and then
  /// call [recoveryKeyShown]: it is never stored and cannot be shown again.
  String? recoveryKeyToShow;

  /// While this device waits to be approved: the code to compare with the approving device.
  String? linkFingerprint;

  /// Devices of this account waiting for this device to approve them.
  List<PendingLink> pendingLinks = [];

  /// Set by the UI while a chat is open, so new messages in it are not counted as unread.
  String? openConversationId;

  /// False while the app is in the background (hidden, paused or detached). Read receipts are only
  /// sent for an open chat while this is true.
  bool foreground = true;
  final _messageSounds = MessageSounds();

  /// Receipt checks wait this long so that a burst of messages makes one receipt.
  final _receiptTimer = Debouncer(const Duration(milliseconds: 1500));

  final Map<String, Conversation> _convs = {};
  int? _device;
  DeviceState _deviceState = DeviceState.approved;
  Uint8List? _localKey;
  Uint8List? _histKey;
  String? _deviceId;
  ({Uint8List secret, Uint8List public})? _linkKeys;
  Timer? _approvalTimer;
  bool _linking = false;
  Realtime? _rt;
  final _subs = <StreamSubscription<dynamic>>[];
  Future<void> _queue = Future.value();
  final Map<String, Timer> _draftExpiry = {};
  final Map<String, _OutgoingDraft> _drafts = {};
  final List<({String conv, ChatMessage message})> _archiveQueue = [];
  Timer? _expiryTimer;
  Timer? _typingNotifyTimer;
  bool _typingNotifyPending = false;
  late _RootKey _rootKey;
  final _rootChanges = _RootChanges();
  bool _disposed = false;

  /// Off until the person turns it on: building a card means the gateway fetches the page, so
  /// the gateway learns that address (never who it is sent to). See docs/MEDIA.md.
  /// Lives in [settings] (synced); kept as a getter so existing callers keep working.
  bool get linkPreviews => settings.linkPreviews;

  /// Settings that stay on this device (app lock, screen privacy). Never synced.
  late final DeviceSettings device = DeviceSettings(store: store, derive: core.deriveKey, kdfSlow: core.kdfSlow);

  /// Sync bookkeeping for the synced settings copy (see app_state_settings.dart).
  final _SettingsSync _sync = _SettingsSync();

  /// Accounts this person has blocked (fetched from the server; see app_state_blocking.dart).
  Set<String> blockedUsernames = <String>{};

  /// Accounts this person has blocked, sorted. Kept for the settings screen.
  List<String> get blockedUsers => blockedUsernames.toList()..sort();

  /// Clock for mutes and pins. Tests replace it.
  DateTime Function() clock = DateTime.now;
  DateTime _now() => clock();

  /// How long "Delete chat" waits before it commits, so Undo can take it back. Tests set it to zero
  /// or a long time.
  Duration deleteUndoWindow = defaultDeleteUndoWindow;

  /// The chat being deleted, while its undo window is open (or after a restart, until it commits).
  PendingDelete? pendingDelete;
  Timer? _deleteTimer;

  final _pushMuteChanges = StreamController<void>.broadcast();

  /// Push notifications for this device (see app_state_push.dart).
  final PushState push = PushState();

  /// The link preview being fetched for the message being sent, if any (shown by the composer).
  final pendingPreview = ValueNotifier<PendingPreview?>(null);

  /// Conversations with an upload in progress.
  final Set<String> busy = {};

  final _blobCache = <String, Uint8List>{};
  final _blobLoading = <String, Future<Uint8List>>{};
  int _blobCacheBytes = 0;

  static const _blobCacheLimit = 96 * 1024 * 1024;

  /// The person's settings (synced across their devices).
  AppSettings settings = AppSettings();

  /// Notifies only when state read by the app root changes: phase and the settings that shape the
  /// theme, text scale, motion and haptics. Message and typing updates do not touch it.
  Listenable get rootChanges => _rootChanges;

  _RootKey _currentRootKey() => (
    phase: phase,
    theme: settings.theme,
    accent: settings.accent,
    textScale: settings.textScale,
    reduceMotion: settings.reduceMotion,
    haptics: settings.haptics,
  );

  void _notifyRootIfChanged() {
    final next = _currentRootKey();
    if (next == _rootKey) return;
    _rootKey = next;
    _rootChanges.notify();
  }

  /// Calls: availability, the call in progress and the ring state (see app_state_calls.dart).
  final CallsState calls = CallsState();

  /// Tests only: use [device] as this device's MLS device, without a server session.
  @visibleForTesting
  void debugSetDevice(int device) => _device = device;

  /// Tests only: a conversation in the list, without the server.
  @visibleForTesting
  void debugAddConversation(Conversation c) => _convs[c.id] = c;

  /// Tests only: the key that seals this device's local copies (normally set at sign-in).
  @visibleForTesting
  void debugSetLocalKey(Uint8List key) => _localKey = key;

  /// Tests only: one log entry, as the realtime layer would hand it over (not queued).
  @visibleForTesting
  Future<void> debugApplyLogEntry(String conversationId, int seq, Uint8List data) =>
      _applyEntry(_convs[conversationId]!, LogEntryDto(seq: seq, kind: 1, data: data));

  /// Tests only: synced settings arriving from another device (the same path as a 409 or a pull).
  @visibleForTesting
  Future<void> debugApplyRemoteSettings(AppSettings remote) {
    _adoptRemote(remote.version, remote.toJson());
    return _enforceDeleted();
  }

  /// Tests only: the settings keys this device has not sent yet.
  @visibleForTesting
  Set<String> get debugDirtySettingKeys => _sync.dirty;

  /// Tests only: act as [name] on this device (its local key), without a server session.
  @visibleForTesting
  Future<void> debugActAs(String name) async {
    username = name;
    _localKey = await store.secretKey('local.$name');
  }

  /// Tests only: take in one decrypted history-archive row (see [YapAppArchive.archiveRow]).
  @visibleForTesting
  void debugApplyArchiveRow(String convId, int seq, Map<String, dynamic> row) =>
      _applyArchiveRow(_convs[convId]!, seq, row);

  String get serverUrl => _serverUrl;

  /// This installation's device id on the server.
  String? get deviceId => _deviceId;

  /// True when the device is approved but has lost its history key (it must be restored with the
  /// recovery key).
  bool get needsHistoryKey => _deviceState == DeviceState.approved && _histKey == null;

  /// The home list's chats in order: pinned first (newest pin first), then by last activity.
  /// Deleted chats, chats waiting out their undo window and declined requests are left out.
  List<Conversation> get chatList => orderChats(_visibleChats(), settings, blocked: blockedUsernames);

  /// Every chat this device holds that is not deleted or declined, unordered.
  Iterable<Conversation> _visibleChats() => _convs.values.where((c) =>
      c.state != ConversationState.declined &&
      c.id != pendingDelete?.conversationId &&
      !isChatDeleted(c, settings.prefOf(c.id), blocked: blockedUsernames));

  /// The chats for one home-screen filter, in [chatList] order.
  List<Conversation> chatsFor(ChatFilter filter) => filterChats(chatList, filter, settings);

  List<Conversation> get conversations {
    final list = _convs.values.toList();
    int rank(Conversation c) => c.state == ConversationState.invited ? 0 : 1;
    list.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      if (r != 0) return r;
      return (b.last?.time ?? DateTime.fromMillisecondsSinceEpoch(0))
          .compareTo(a.last?.time ?? DateTime.fromMillisecondsSinceEpoch(0));
    });
    return list;
  }

  Conversation? conversation(String id) => _convs[id];

  @override
  void notifyListeners() {
    if (_disposed) return;
    // A full notification already carries the latest typing state, so drop any pending trailing one.
    _typingNotifyTimer?.cancel();
    _typingNotifyTimer = null;
    _typingNotifyPending = false;
    // Update the root first: a listener that throws must not leave the root on an old phase or theme.
    _notifyRootIfChanged();
    super.notifyListeners();
    // A call in progress follows the group's key schedule: rotate when the epoch moved on.
    if (calls.session != null) callsOnStateChanged();
  }

  @override
  void dispose() {
    _disposed = true;
    _typingNotifyTimer?.cancel();
    _typingNotifyTimer = null;
    _rootChanges.dispose();
    _approvalTimer?.cancel();
    _expiryTimer?.cancel();
    _deleteTimer?.cancel();
    _pushMuteChanges.close();
    push.dispose();
    _messageSounds.dispose();
    _receiptTimer.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    for (final t in _draftExpiry.values) {
      t.cancel();
    }
    for (final d in _drafts.values) {
      d.timer?.cancel();
    }
    _rt?.close();
    api.close();
    for (final timer in calls.ringTimers.values) {
      timer.cancel();
    }
    calls.ringTimers.clear();
    final call = calls.session;
    if (call != null) {
      calls.session = null;
      call.switchTimer?.cancel();
      unawaited(_disposeMedia(call));
    }
    pendingPreview.dispose();
    super.dispose();
  }
}

class _RootChanges extends ChangeNotifier {
  void notify() => notifyListeners();
}

typedef _RootKey = ({
  Phase phase,
  ThemePreference theme,
  String accent,
  double textScale,
  bool reduceMotion,
  bool haptics,
});

class _OutgoingDraft {
  String pending = '';
  String lastSent = '';
  int seq = 0;
  Timer? timer;
  DateTime? lastFrameAt;
}
