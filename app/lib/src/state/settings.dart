// Settings that follow the person across devices (global) and per-chat overrides.
//
// The whole [AppSettings] value is JSON, sealed under the account's history key and stored on the
// server through `/api/v1/account/settings` (the server only ever sees ciphertext). A per-chat
// override ([ChatSettings]) is persisted with the conversation on this device only; it is NOT part
// of the synced blob. Fields that only make sense on one device (app lock, screen privacy) are NOT
// here: see `DeviceSettings` in settings_device.dart.
//
// Rule for anything that changes what other people see: the setting only changes what *I* send.
// Turning typing previews off hides my draft from others; it does not hide theirs from me.

import 'dart:convert';
import 'dart:typed_data';

/// What this person's app sends while they type.
enum TypingMode {
  /// The other people see the draft as it is typed.
  preview,

  /// The other people only see "typing…".
  indicator,

  /// Nothing is sent while typing.
  off,
}

enum ThemePreference { system, light, dark }

/// How photos are prepared before they are sent. Standard shrinks the long edge to 2560 px (JPEG);
/// original keeps the pixels (metadata is still stripped when that setting is on).
enum PhotoQuality { standard, original }

/// Who may start a chat with me or add me to a group (kept on the server so it can refuse).
enum Audience { everyone, nobody }

/// Pointer to an account's E2EE profile photo blob on the server.
/// [version] is a positive monotonic version; when [key] is null (`isRemoved == true`), this
/// record is a removal tombstone so older versions can never resurrect a deleted avatar.
class AvatarRef {
  AvatarRef({required this.version, Uint8List? key})
      : assert(version > 0),
        assert(key == null || key.length == 32),
        key = key == null ? null : Uint8List.fromList(key);

  final int version;
  final Uint8List? key;

  bool get isRemoved => key == null;

  Map<String, dynamic> toJson() => isRemoved
      ? {'v': version, 'rm': true}
      : {'v': version, 'k': base64Url.encode(key!).replaceAll('=', '')};

  /// Validates and parses an untrusted avatar pointer. Returns null on any invalid shape.
  static AvatarRef? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final v = raw['v'];
    if (v is! int || v <= 0) return null;
    if (raw['rm'] == true) {
      return AvatarRef(version: v, key: null);
    }
    final k = raw['k'];
    if (k is! String || k.isEmpty) return null;
    try {
      final decoded = base64Url.decode(base64Url.normalize(k));
      if (decoded.length != 32) return null;
      return AvatarRef(version: v, key: Uint8List.fromList(decoded));
    } on FormatException {
      return null;
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! AvatarRef || other.version != version) return false;
    final a = key, b = other.key;
    if (a == null || b == null) return a == null && b == null;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(version, key == null ? null : Object.hashAll(key!));
}

class AppSettings {
  AppSettings({
    this.typingMode = TypingMode.preview,
    this.sendDelivered = true,
    this.sendRead = true,
    this.linkPreviews = false,
    this.stripPhotoMetadata = true,
    this.disappearAfterSeconds = 0,
    this.theme = ThemePreference.system,
    this.textScale = 1.0,
    this.reduceMotion = false,
    this.enterToSend = true,
    this.callsStartWithCamera = false,
    this.callsStartWithMic = true,
    this.renderMarkdown = true,
    this.confirmLinks = true,
    this.accent = 'tidepool',
    this.photoQuality = PhotoQuality.standard,
    this.notifyDesktop = false,
    this.notifyShowSender = false,
    this.sounds = false,
    this.haptics = true,
    this.avatar,
    Map<String, ChatPref>? chatPrefs,
    this.version = 0,
  }) : chatPrefs = chatPrefs ?? <String, ChatPref>{};

  TypingMode typingMode;

  /// Send "delivered" receipts (this device got the message).
  bool sendDelivered;

  /// Send "read" receipts (I opened the chat and saw it).
  bool sendRead;

  /// Build link cards for links I send (the server fetches the page for me).
  bool linkPreviews;

  /// Remove location and camera details from photos before sending.
  bool stripPhotoMetadata;

  /// New chats start with this timer (0 = messages stay).
  int disappearAfterSeconds;
  ThemePreference theme;
  double textScale;
  bool reduceMotion;
  bool enterToSend;
  bool callsStartWithCamera;
  bool callsStartWithMic;
  bool renderMarkdown;

  /// Ask before opening a link, showing the real address.
  bool confirmLinks;

  /// Id of the accent palette (see the design system). Unknown ids fall back to the default.
  String accent;
  PhotoQuality photoQuality;

  /// Desktop browser notifications (Web Push) or native push are on for this account's devices.
  /// Each device still has to ask its own permission.
  bool notifyDesktop;

  /// Put the sender's username in a push notification. Off: the notification only says "New message".
  bool notifyShowSender;

  /// Soft sounds for sending and receiving. Off by default.
  bool sounds;

  /// Haptic ticks where the platform allows them.
  bool haptics;

  /// Pointer to this account's own E2EE profile photo (synced across devices).
  AvatarRef? avatar;

  /// Per-chat state that follows the person across devices (pins, mutes, deleted chats), by
  /// conversation id. Entries equal to the default are not stored.
  final Map<String, ChatPref> chatPrefs;

  ChatPref prefOf(String conversationId) => chatPrefs[conversationId] ?? const ChatPref();

  /// Version of the server copy this value was loaded from or saved as (not part of the JSON).
  int version;

  /// The automatic download rules of older versions, which were synced with these settings. They
  /// now live on the device (see DeviceSettings). Read once from an old copy, never written.
  ({bool? images, bool? videos, int? filesMb})? legacyAutoLoad;

  Map<String, dynamic> toJson() => {
    'typing': typingMode.name,
    'delivered': sendDelivered,
    'read': sendRead,
    'previews': linkPreviews,
    'strip': stripPhotoMetadata,
    'timer': disappearAfterSeconds,
    'theme': theme.name,
    'scale': textScale,
    'calm': reduceMotion,
    'enterSend': enterToSend,
    'callCam': callsStartWithCamera,
    'callMic': callsStartWithMic,
    'md': renderMarkdown,
    'confirmLinks': confirmLinks,
    'accent': accent,
    'photoQ': photoQuality.name,
    'notify': notifyDesktop,
    'notifyFrom': notifyShowSender,
    'sounds': sounds,
    'haptics': haptics,
    if (avatar != null) 'avatar': avatar!.toJson(),
    if (chatPrefs.values.any((p) => !p.isDefault))
      'chats': {
        for (final e in chatPrefs.entries)
          if (!e.value.isDefault) e.key: e.value.toJson(),
      },
  };

  /// Tolerant of missing and unknown keys: settings written by a newer or older app still load.
  factory AppSettings.fromJson(Map<String, dynamic> j, {int version = 0}) {
    T pick<T extends Enum>(List<T> values, Object? v, T fallback) =>
        values.where((e) => e.name == v).firstOrNull ?? fallback;
    bool b(String k, bool d) => j[k] is bool ? j[k] as bool : d;
    int n(String k, int d) => j[k] is int ? j[k] as int : d;
    final scale = j['scale'];
    final hasLegacy = ['dlImages', 'dlVideos', 'dlFilesMb'].any(j.containsKey);
    final settings = AppSettings(
      version: version,
      typingMode: pick(TypingMode.values, j['typing'], TypingMode.preview),
      sendDelivered: b('delivered', true),
      sendRead: b('read', true),
      linkPreviews: b('previews', false),
      stripPhotoMetadata: b('strip', true),
      disappearAfterSeconds: n('timer', 0),
      theme: pick(ThemePreference.values, j['theme'], ThemePreference.system),
      textScale: scale is num ? scale.toDouble().clamp(0.8, 1.6) : 1.0,
      reduceMotion: b('calm', false),
      enterToSend: b('enterSend', true),
      callsStartWithCamera: b('callCam', false),
      callsStartWithMic: b('callMic', true),
      renderMarkdown: b('md', true),
      confirmLinks: b('confirmLinks', true),
      accent: j['accent'] is String && (j['accent'] as String).isNotEmpty ? j['accent'] as String : 'tidepool',
      photoQuality: pick(PhotoQuality.values, j['photoQ'], PhotoQuality.standard),
      notifyDesktop: b('notify', false),
      notifyShowSender: b('notifyFrom', false),
      sounds: b('sounds', false),
      haptics: b('haptics', true),
      avatar: AvatarRef.tryFromJson(j['avatar']),
      chatPrefs: {
        if (j['chats'] is Map)
          for (final e in (j['chats'] as Map).entries)
            if (e.key is String && e.value is Map) e.key as String: ChatPref.fromJson((e.value as Map).cast<String, dynamic>()),
      },
    );
    if (hasLegacy) {
      settings.legacyAutoLoad = (
        images: j['dlImages'] is bool ? j['dlImages'] as bool : null,
        videos: j['dlVideos'] is bool ? j['dlVideos'] as bool : null,
        filesMb: j['dlFilesMb'] is int ? j['dlFilesMb'] as int : null,
      );
    }
    return settings;
  }

  AppSettings copy() => AppSettings.fromJson(toJson(), version: version);
}

/// State of one chat that follows the person to all their devices (part of the synced settings).
/// Everything here is private: the server only ever sees the sealed blob.
class ChatPref {
  const ChatPref({this.pinnedAt, this.muteUntil, this.deletedUpTo = 0, this.markedUnread = false});

  /// When the chat was pinned (epoch milliseconds). Null: not pinned. Pinned chats sort by this, newest first.
  final int? pinnedAt;

  /// Muted until this time (epoch milliseconds). -1: until turned off. Null: not muted.
  final int? muteUntil;

  /// "Delete chat": every message with a sequence number up to this one is hidden and erased on every
  /// device. The chat is gone from the list until a newer message arrives. 0: nothing deleted.
  final int deletedUpTo;

  /// "Mark as unread": shows an unread dot until the chat is opened.
  final bool markedUnread;

  bool get isPinned => pinnedAt != null;
  bool isMutedAt(DateTime now) => muteUntil != null && (muteUntil! < 0 || now.millisecondsSinceEpoch < muteUntil!);
  bool get isDefault => pinnedAt == null && muteUntil == null && deletedUpTo == 0 && !markedUnread;

  ChatPref copyWith({
    Object? pinnedAt = _keep,
    Object? muteUntil = _keep,
    int? deletedUpTo,
    bool? markedUnread,
  }) => ChatPref(
    pinnedAt: identical(pinnedAt, _keep) ? this.pinnedAt : pinnedAt as int?,
    muteUntil: identical(muteUntil, _keep) ? this.muteUntil : muteUntil as int?,
    deletedUpTo: deletedUpTo ?? this.deletedUpTo,
    markedUnread: markedUnread ?? this.markedUnread,
  );
  static const Object _keep = Object();

  Map<String, dynamic> toJson() => {
    'pin': ?pinnedAt,
    'mute': ?muteUntil,
    if (deletedUpTo > 0) 'del': deletedUpTo,
    if (markedUnread) 'unread': true,
  };

  factory ChatPref.fromJson(Map<String, dynamic> j) => ChatPref(
    pinnedAt: j['pin'] is int ? j['pin'] as int : null,
    muteUntil: j['mute'] is int ? j['mute'] as int : null,
    deletedUpTo: j['del'] is int && (j['del'] as int) > 0 ? j['del'] as int : 0,
    markedUnread: j['unread'] == true,
  );
}

/// Overrides for one chat. A null field means "use the global setting".
class ChatSettings {
  ChatSettings({this.typingMode, this.sendDelivered, this.sendRead, this.disappearAfterSeconds, this.muted = false});

  TypingMode? typingMode;
  bool? sendDelivered;
  bool? sendRead;
  int? disappearAfterSeconds;

  /// Legacy mute flag, read from old copies only. Never written; see [ChatPref.muteUntil].
  bool muted;

  bool get isDefault => typingMode == null && sendDelivered == null && sendRead == null && disappearAfterSeconds == null;

  /// `muted` is no longer written: mutes live in [ChatPref] (synced). It is still read, once, to
  /// migrate old copies (see migrateLegacyMutes in app_state_chat_actions.dart).
  Map<String, dynamic> toJson() => {
    if (typingMode != null) 'typing': typingMode!.name,
    if (sendDelivered != null) 'delivered': sendDelivered,
    if (sendRead != null) 'read': sendRead,
    if (disappearAfterSeconds != null) 'timer': disappearAfterSeconds,
  };

  factory ChatSettings.fromJson(Map<String, dynamic>? j) {
    if (j == null) return ChatSettings();
    return ChatSettings(
      typingMode: TypingMode.values.where((e) => e.name == j['typing']).firstOrNull,
      sendDelivered: j['delivered'] is bool ? j['delivered'] as bool : null,
      sendRead: j['read'] is bool ? j['read'] as bool : null,
      disappearAfterSeconds: j['timer'] is int ? j['timer'] as int : null,
      muted: j['muted'] == true,
    );
  }
}

/// The value that applies in one chat: its own override, else the global setting.
extension EffectiveSettings on AppSettings {
  TypingMode typingFor(ChatSettings chat) => chat.typingMode ?? typingMode;
  bool deliveredFor(ChatSettings chat) => chat.sendDelivered ?? sendDelivered;
  bool readFor(ChatSettings chat) => chat.sendRead ?? sendRead;
  int timerFor(ChatSettings chat) => chat.disappearAfterSeconds ?? disappearAfterSeconds;
}
