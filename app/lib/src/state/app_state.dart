// The app's brain: authentication, the device and its encryption state, conversations, the
// realtime connection, live typing, and multiple devices per account. UI can listen to scoped
// listenables (`rootChanges`, `callChanges`, `lockChanges`, `chatListChanges`, `messagesChanges`,
// `typingChanges`) or to `YapApp` itself as a ChangeNotifier.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../api/realtime.dart';
import '../audio/message_sounds.dart';
import '../audio/voice_limits.dart';
import '../audio/voice_recorder.dart';
import '../calls/call_keys.dart';
import '../calls/call_media.dart';
import '../calls/livekit_media.dart';
import '../core/codec.dart';
import '../core/yap_core.dart';
import '../data/local_store.dart';
import '../data/tab_lock.dart';
import '../platform/native_call_bridge.dart';
import '../push/push_registrar.dart';
import '../ui/strings/calls.dart';
import '../ui/strings/chat.dart';
import '../ui/strings/groups.dart';
import '../ui/strings/media.dart';
import '../ui/strings/settings.dart';
import '../ui/strings/timer.dart';
import '../ui/strings/voice.dart';
import 'attachment_failure.dart';
import 'avatar_encoder.dart';
import 'call_session.dart';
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
import 'settings.dart';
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
part 'app_state_avatars.dart';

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
  YapApp({
    required this.core,
    required this.store,
    required String serverUrl,
    this.deviceLabel = 'This device',
    TabLock? tabLock,
  })  : api = ApiClient(serverUrl),
        _serverUrl = serverUrl,
        _tabLock = tabLock ?? createPlatformTabLock() {
    _rootKey = _currentRootKey();
    _lockKey = _currentLockKey();
    _callKey = _currentCallKey();
    device.addListener(_onDeviceChanged);
  }

  static final _queueZoneKey = Object();

  final YapCore core;
  final LocalStore store;
  final TabLock _tabLock;
  bool _multiTabConflict = false;

  /// True on Web when another browser tab currently holds the MLS session lock for this account.
  /// While true, this tab pauses realtime sync to prevent dual-tab MLS generation collisions until
  /// the user calls [takeOverSession].
  bool get multiTabConflict => _multiTabConflict;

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
  final Map<String, Future<void>> _loadingMessages = {};
  final Map<String, Future<void>> _outboxQueues = {};
  int _localMsgSeq = 0;
  Timer? _persistTimer;
  bool _convsDirty = false;
  final Set<String> _dirtyMsgConvs = {};
  Future<void> _persistChain = Future.value();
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
  final Set<String> _typingDirtyConvs = {};

  late _RootKey _rootKey;
  late _LockKey _lockKey;
  late String _callKey;
  final _rootChanges = _Signal();
  final _callChanges = _Signal();
  final _lockChanges = _Signal();
  final _chatListChanges = _Signal();
  final _avatarChanges = _Signal();
  final Map<String, _Signal> _messageChanges = {};
  final Map<String, _Signal> _typingChanges = {};
  final Map<String, int> _notifiedRevisions = {};
  String _messagesGlobalKey = '';
  bool _disposed = false;

  final Map<String, AvatarRef> _avatarIndex = {};
  final Map<String, Uint8List> _avatarCache = {};
  int _avatarCacheBytes = 0;
  final Map<String, Future<void>> _avatarLoading = {};
  final Map<String, DateTime> _avatarBackoffUntil = {};
  final List<String> _avatarDiskOrder = [];
  Future<void> _avatarIndexSaveChain = Future.value();

  /// Off until the person turns it on: building a card means the gateway fetches the page, so
  /// the gateway learns that address (never who it is sent to). See docs/MEDIA.md.
  /// Lives in [settings] (synced); kept as a getter so existing callers keep working.
  bool get linkPreviews => settings.linkPreviews;

  /// Settings that stay on this device (app lock, screen privacy). Never synced.
  late final DeviceSettings device = DeviceSettings(
    store: store,
    derive: core.deriveKey,
    kdfSlow: core.kdfSlowAsync,
  );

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
  final List<_BlobLoadJob> _blobQueue = [];
  final Map<String, _BlobLoadJob> _blobQueuedById = {};
  int _blobInFlight = 0;
  int _blobCacheBytes = 0;

  static bool get _isDesktopPlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows);

  static int get _blobCacheLimit =>
      _isDesktopPlatform ? 48 * 1024 * 1024 : 20 * 1024 * 1024;

  static const _maxCacheableBlobBytes = 8 * 1024 * 1024;

  static int get _maxConcurrentBlobLoads => _isDesktopPlatform ? 6 : 4;

  /// Synchronously peeks at the in-memory decrypted attachment cache (null on miss).
  Uint8List? cachedAttachmentBytes(String id) => _blobCache[id];

  /// The person's settings (synced across their devices).
  AppSettings settings = AppSettings();

  /// Notifies only when state read by the app root changes: phase and the settings that shape the
  /// theme, text scale, motion and haptics. Message and typing updates do not touch it.
  Listenable get rootChanges => _rootChanges;

  /// Notifies when call state changes: active call, failed call, ringing, ongoing calls, or media.
  Listenable get callChanges => _callChanges;

  /// Notifies when phase or app-lock/PIN settings change.
  Listenable get lockChanges => _lockChanges;

  /// Notifies when the conversation list, previews, unreads, pins, mutes, pending deletes,
  /// blocked users, or connection status change (not on live typing!).
  Listenable get chatListChanges => _chatListChanges;

  /// Notifies when any decoded avatar bytes or own/peer avatar pointer changes.
  Listenable get avatarChanges => _avatarChanges;

  /// Whether this account currently has a non-removed profile photo set.
  bool get hasOwnAvatar => settings.avatar != null && !settings.avatar!.isRemoved;

  /// Notifies when messages, pins, edits, receipts, reactions, expiry, or membership change for
  /// one conversation (not on live typing!).
  Listenable messagesChanges(String convId) => _messageChanges.putIfAbsent(convId, () {
        final c = _convs[convId];
        if (c != null) _notifiedRevisions[convId] = c.revision;
        return _Signal();
      });

  /// Notifies when live typing preview or indicators change for one conversation (without firing
  /// `messagesChanges`, `callChanges`, `lockChanges`, `chatListChanges`, or `rootChanges`).
  Listenable typingChanges(String convId) => _typingChanges.putIfAbsent(convId, _Signal.new);

  _RootKey _currentRootKey() => (
    phase: phase,
    theme: settings.theme,
    accent: settings.accent,
    textScale: settings.textScale,
    reduceMotion: settings.reduceMotion,
    haptics: settings.haptics,
    multiTabConflict: _multiTabConflict,
  );

  _LockKey _currentLockKey() => (
    phase: phase,
    hasPin: device.hasPin,
    lockTimeout: device.lockTimeout,
    hideInSwitcher: device.hideInSwitcher,
  );

  String _currentCallKey() {
    final s = calls.session;
    final f = calls.failed;
    final out = StringBuffer()
      ..write(calls.enabled)
      ..write('|')
      ..write(s == null ? '-' : '${s.callId}:${s.state.index}:${s.screenOpen}:${s.mic}:${s.camera}:${s.screen}:${s.speakerphone}:${s.reconnecting}:${s.notice}:${s.mediaSignature}')
      ..write('|')
      ..write(f == null ? '-' : '${f.callId}:${f.failure.index}')
      ..write('|')
      ..write(calls.activeCallLookupFailed.length)
      ..write('|');
    for (final e in calls.ongoingByChat.entries) {
      out
        ..write(e.key)
        ..write('=')
        ..write(e.value.callId)
        ..write(',');
    }
    out.write('|');
    for (final c in _convs.values) {
      if (c.incomingCall != null) {
        out
          ..write(c.id)
          ..write(':')
          ..write(c.incomingCall!.callId)
          ..write(',');
      }
    }
    return out.toString();
  }

  String _currentMessagesGlobalKey() {
    final blocked = blockedUsernames.toList()..sort();
    return '${phase.index}|${settings.renderMarkdown}|${settings.confirmLinks}|${settings.sendRead}|${settings.sendDelivered}|${settings.typingMode.index}|${blocked.join(",")}|${busy.join(",")}';
  }

  void _onDeviceChanged() {
    if (_disposed) return;
    _notifyLockIfChanged();
  }

  void _notifyRootIfChanged() {
    final next = _currentRootKey();
    if (next == _rootKey) return;
    _rootKey = next;
    _rootChanges.notify();
  }

  void _notifyLockIfChanged() {
    final next = _currentLockKey();
    if (next == _lockKey) return;
    _lockKey = next;
    _lockChanges.notify();
  }

  void _notifyCallIfChanged({bool force = false}) {
    final next = _currentCallKey();
    if (!force && next == _callKey) return;
    _callKey = next;
    _callChanges.notify();
  }

  void _notifyMessagesIfChanged({bool forceAll = false}) {
    if (_messageChanges.isEmpty) return;
    final gKey = _currentMessagesGlobalKey();
    final globalChanged = forceAll || gKey != _messagesGlobalKey;
    _messagesGlobalKey = gKey;
    for (final id in _messageChanges.keys.toList()) {
      final c = _convs[id];
      final rev = c?.revision;
      final prev = _notifiedRevisions[id];
      if (globalChanged || rev != prev) {
        if (rev == null) {
          _notifiedRevisions.remove(id);
        } else {
          _notifiedRevisions[id] = rev;
        }
        _messageChanges[id]?.notify();
      }
    }
  }

  /// Typing-only notification: fires `typingChanges(convId)` and `YapApp` listeners without
  /// touching `messagesChanges`, `callChanges`, `lockChanges`, `chatListChanges`, `rootChanges`,
  /// or `callsOnStateChanged`.
  void _notifyTypingOnly(Set<String> convIds) {
    if (_disposed) return;
    for (final id in convIds) {
      _typingChanges[id]?.notify();
    }
    super.notifyListeners();
  }

  /// Call-only notification: fires `callChanges` and `YapApp` listeners without rebuilding
  /// message lists, chat list, lock gate, root theme, or re-running `callsOnStateChanged`.
  void _notifyCallOnly() {
    if (_disposed) return;
    _notifyCallIfChanged(force: true);
    super.notifyListeners();
  }

  /// General state notification with fine-grained control over whether MLS membership changed
  /// (and thus whether `callsOnStateChanged` must inspect the MLS epoch).
  void _notifyStateChange({bool mlsChanged = false, bool forceCall = false}) {
    if (_disposed) return;
    // Flush any pending typing notifications cleanly before the general update.
    _typingNotifyTimer?.cancel();
    _typingNotifyTimer = null;
    _typingNotifyPending = false;
    if (_typingDirtyConvs.isNotEmpty) {
      final dirty = Set<String>.of(_typingDirtyConvs);
      _typingDirtyConvs.clear();
      for (final id in dirty) {
        _typingChanges[id]?.notify();
      }
    }
    // Update the root first: a listener that throws must not leave the root on an old phase or theme.
    _notifyRootIfChanged();
    _notifyLockIfChanged();
    _notifyMessagesIfChanged();
    _notifyCallIfChanged(force: forceCall);
    _chatListChanges.notify();
    super.notifyListeners();
    if (mlsChanged && calls.session != null) callsOnStateChanged();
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
    await device.setActiveUser(name);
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
  void notifyListeners() => _notifyStateChange(mlsChanged: true);

  @override
  void dispose() {
    if (_convsDirty || _dirtyMsgConvs.isNotEmpty) {
      unawaited(flushPendingSaves().catchError((Object _) {}));
    }
    _disposed = true;
    _persistTimer?.cancel();
    _persistTimer = null;
    _tabLock.dispose();
    _cancelQueuedBlobLoads();
    _outboxQueues.clear();
    device.removeListener(_onDeviceChanged);
    _typingNotifyTimer?.cancel();
    _typingNotifyTimer = null;
    _typingDirtyConvs.clear();
    _rootChanges.dispose();
    _callChanges.dispose();
    _lockChanges.dispose();
    _chatListChanges.dispose();
    _avatarChanges.dispose();
    for (final s in _messageChanges.values) {
      s.dispose();
    }
    _messageChanges.clear();
    for (final s in _typingChanges.values) {
      s.dispose();
    }
    _typingChanges.clear();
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
    for (final s in calls.nativeSubs) {
      s.cancel();
    }
    calls.nativeSubs.clear();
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

class _Signal extends ChangeNotifier {
  void notify() => notifyListeners();
}

typedef _RootKey = ({
  Phase phase,
  ThemePreference theme,
  String accent,
  double textScale,
  bool reduceMotion,
  bool haptics,
  bool multiTabConflict,
});

typedef _LockKey = ({
  Phase phase,
  bool hasPin,
  LockTimeout lockTimeout,
  bool hideInSwitcher,
});

class _OutgoingDraft {
  String pending = '';
  String lastSent = '';
  int seq = 0;
  Timer? timer;
  DateTime? lastFrameAt;
}

class _BlobLoadJob {
  _BlobLoadJob({
    required this.attachment,
    required this.keep,
    required this.completer,
  });

  final Attachment attachment;
  bool keep;
  final Completer<Uint8List> completer;
  final List<bool Function()> stillNeededChecks = [];
  bool hasUnconditionalCaller = false;

  bool get isStillNeeded {
    if (hasUnconditionalCaller || stillNeededChecks.isEmpty) return true;
    for (final check in stillNeededChecks) {
      try {
        if (check()) return true;
      } catch (_) {
        return true;
      }
    }
    return false;
  }
}
