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

/// Who may start a chat with me or add me to a group (kept on the server so it can refuse).
enum Audience { everyone, nobody }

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
    this.version = 0,
  });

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

/// Overrides for one chat. A null field means "use the global setting".
class ChatSettings {
  ChatSettings({this.typingMode, this.sendDelivered, this.sendRead, this.disappearAfterSeconds, this.muted = false});

  TypingMode? typingMode;
  bool? sendDelivered;
  bool? sendRead;
  int? disappearAfterSeconds;
  bool muted;

  bool get isDefault =>
      typingMode == null && sendDelivered == null && sendRead == null && disappearAfterSeconds == null && !muted;

  Map<String, dynamic> toJson() => {
    if (typingMode != null) 'typing': typingMode!.name,
    if (sendDelivered != null) 'delivered': sendDelivered,
    if (sendRead != null) 'read': sendRead,
    if (disappearAfterSeconds != null) 'timer': disappearAfterSeconds,
    if (muted) 'muted': true,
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
