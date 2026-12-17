import 'dart:convert';
import 'dart:typed_data';

import '../audio/voice_limits.dart';
import '../ui/strings/voice.dart';
import 'call_session.dart';
import 'settings.dart';

/// What kind of thing an attachment is, from its MIME type (the sender's claim: never trusted
/// for anything but choosing how to display it).
enum AttachmentKind { image, video, audio, voice, file }

bool _isAudioMime(String mime) => mime.toLowerCase().startsWith('audio/');

/// A file sent in a message. The bytes live on the server, encrypted under [key]; this record
/// (with the key) only ever exists inside end-to-end encrypted messages and in local storage.
class Attachment {
  Attachment({
    required this.id,
    required this.key,
    required this.name,
    required this.mime,
    required this.size,
    this.width,
    this.height,
    this.voice = false,
    this.durationMs,
    this.peaks,
  });

  /// Server-side blob id.
  final String id;

  /// 32-byte file key.
  final Uint8List key;
  final String name;
  final String mime;

  /// Size of the original file in bytes.
  final int size;
  final int? width;
  final int? height;

  /// Written as `kd: "voice"`. Only audio attachments are voice messages (see [isVoice]).
  final bool voice;

  /// Length of a voice message in milliseconds (`du`), or null when unknown.
  final int? durationMs;

  /// [voicePeakCount] waveform peaks, each 0..255 (`pk`), or null when unknown.
  final List<int>? peaks;

  /// A voice message: an audio attachment the sender marked as voice. Old clients see a plain
  /// audio file.
  bool get isVoice => voice && _isAudioMime(mime);

  AttachmentKind get kind {
    final m = mime.toLowerCase();
    if (isVoice) return AttachmentKind.voice;
    if (m.startsWith('image/') && m != 'image/svg+xml') return AttachmentKind.image;
    if (m.startsWith('video/')) return AttachmentKind.video;
    if (m.startsWith('audio/')) return AttachmentKind.audio;
    return AttachmentKind.file;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'k': base64Url.encode(key).replaceAll('=', ''),
        'n': name,
        'm': mime,
        's': size,
        if (width != null) 'w': width,
        if (height != null) 'h': height,
        if (isVoice) 'kd': 'voice',
        if (isVoice && durationMs != null) 'du': durationMs,
        if (isVoice && peaks != null) 'pk': peaks,
      };

  /// Returns null for a malformed entry (a peer's message is untrusted input).
  static Attachment? tryFromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], k = j['k'], n = j['n'], m = j['m'], sz = j['s'];
    if (id is! String || k is! String || n is! String || m is! String || sz is! int) return null;
    try {
      final key = base64Url.decode(base64Url.normalize(k));
      if (key.length != 32 || sz < 0) return null;
      // Voice fields are optional and tolerant: a bad one is ignored, never the whole attachment.
      final voice = j['kd'] == 'voice' && _isAudioMime(m);
      return Attachment(
        id: id,
        key: Uint8List.fromList(key),
        name: n,
        mime: m,
        size: sz,
        width: j['w'] is int ? j['w'] as int : null,
        height: j['h'] is int ? j['h'] as int : null,
        voice: voice,
        durationMs: voice ? _voiceDurationFrom(j['du']) : null,
        peaks: voice ? _voicePeaksFrom(j['pk']) : null,
      );
    } on FormatException {
      return null;
    }
  }

  static List<Attachment> listFromJson(Object? j) =>
      j is List ? [for (final a in j) ?tryFromJson(a)] : const [];
}

/// `du`: a whole number of milliseconds. Negative or non-integer values are ignored, and a
/// longer-than-allowed length is clamped to the limit.
int? _voiceDurationFrom(Object? du) {
  if (du is! int || du < 0) return null;
  return du > maxVoiceMs ? maxVoiceMs : du;
}

/// `pk`: exactly [voicePeakCount] integers. Any other shape is ignored as a whole (a partial
/// waveform would be misleading); each value is clamped to 0..255.
List<int>? _voicePeaksFrom(Object? pk) {
  if (pk is! List || pk.length != voicePeakCount) return null;
  final out = <int>[];
  for (final p in pk) {
    if (p is! int) return null;
    out.add(p < 0 ? 0 : (p > 255 ? 255 : p));
  }
  return out;
}

/// A link card shown under a message. The sender's app builds it; the recipient never contacts
/// the linked site (that would reveal their address to it).
class LinkPreview {
  LinkPreview({required this.url, this.title, this.description, this.site, this.image});
  final String url;
  final String? title;
  final String? description;
  final String? site;

  /// Preview picture, stored as an encrypted attachment like any other file.
  final Attachment? image;

  Map<String, dynamic> toJson() => {
        'u': url,
        if (title != null) 't': title,
        if (description != null) 'd': description,
        if (site != null) 's': site,
        if (image != null) 'i': image!.toJson(),
      };

  static LinkPreview? tryFromJson(Object? j) {
    if (j is! Map || j['u'] is! String) return null;
    return LinkPreview(
      url: j['u'] as String,
      title: j['t'] is String ? j['t'] as String : null,
      description: j['d'] is String ? j['d'] as String : null,
      site: j['s'] is String ? j['s'] as String : null,
      image: Attachment.tryFromJson(j['i']),
    );
  }

  static List<LinkPreview> listFromJson(Object? j) =>
      j is List ? [for (final p in j) ?tryFromJson(p)] : const [];
}

/// A link preview that is being fetched for the message being sent. [skip] sends the message
/// without the card.
class PendingPreview {
  PendingPreview({required this.url, required this.skip});
  final String url;
  final void Function() skip;
}

class ChatMessage {
  ChatMessage({
    required this.seq,
    required this.mine,
    required this.time,
    required this.text,
    this.attachments = const [],
    this.previews = const [],
    this.sender = '',
    this.ctl,
    this.data,
    this.ex = 0,
  });

  /// Seconds after [time] when this message is deleted on every device (0: it stays). Stamped by
  /// the sender from the chat's timer (`ex` in the encrypted payload).
  final int ex;

  /// When this message expires, or null if it does not.
  DateTime? get expiresAt => ex > 0 ? time.add(Duration(seconds: ex)) : null;

  /// Whether this message has expired by [now].
  bool expiredAt(DateTime now) => ex > 0 && !now.isBefore(time.add(Duration(seconds: ex)));

  /// Username of the author (authenticated by MLS). Empty for messages stored by older versions.
  final String sender;

  /// Set on control messages: `rcpt` (receipt watermarks), `meta` (group name), `timer`
  /// (disappearing messages), `sys` (a line like "ana added bo"; the only kind that is shown).
  /// See docs/V2_PLAN.md. Null for ordinary messages.
  final String? ctl;

  /// Payload of a control message.
  final Map<String, dynamic>? data;

  bool get isSystem => ctl == 'sys';

  /// Server sequence number (the order of the conversation's log).
  final int seq;

  /// Written by this account (on this device or another of its devices).
  final bool mine;
  final DateTime time;
  final String text;
  final List<Attachment> attachments;
  final List<LinkPreview> previews;

  /// Short description for the chat list and notifications.
  String get summary {
    if (text.isNotEmpty || isSystem) return text;
    if (attachments.isEmpty) return '';
    final a = attachments.first;
    final what = switch (a.kind) {
      AttachmentKind.image => 'Photo',
      AttachmentKind.video => 'Video',
      AttachmentKind.audio => 'Audio',
      AttachmentKind.voice => VoiceStrings.summary,
      AttachmentKind.file => a.name,
    };
    return attachments.length > 1 ? '$what +${attachments.length - 1}' : what;
  }

  Map<String, dynamic> toJson() => {
        's': seq,
        'm': mine,
        't': time.millisecondsSinceEpoch,
        'x': text,
        if (attachments.isNotEmpty) 'a': [for (final a in attachments) a.toJson()],
        if (previews.isNotEmpty) 'p': [for (final p in previews) p.toJson()],
        if (sender.isNotEmpty) 'u': sender,
        if (ctl != null) 'c': ctl,
        if (data != null) 'd': data,
        if (ex > 0) 'ex': ex,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        ex: j['ex'] is int ? j['ex'] as int : 0,
        sender: j['u'] is String ? j['u'] as String : '',
        ctl: j['c'] is String ? j['c'] as String : null,
        data: j['d'] is Map ? Map<String, dynamic>.from(j['d'] as Map) : null,
        seq: j['s'] as int,
        mine: j['m'] as bool,
        time: DateTime.fromMillisecondsSinceEpoch(j['t'] as int),
        text: j['x'] as String,
        attachments: Attachment.listFromJson(j['a']),
        previews: LinkPreview.listFromJson(j['p']),
      );
}

/// One person's live typing in a chat: a draft (preview) or just "typing" (indicator).
class LiveDraft {
  LiveDraft({required this.sender, required this.text, required this.indicator, required this.seq});
  final String sender;

  /// Empty when [indicator] is true.
  final String text;

  /// The sender only shares that they are typing, not what.
  final bool indicator;
  final int seq;
}

/// A person in a conversation as the server lists them (`state`: joined, invited, declined,
/// left, removed).
class GroupMember {
  GroupMember({required this.username, required this.state});
  final String username;
  final String state;

  bool get active => state == 'joined' || state == 'invited';

  Map<String, dynamic> toJson() => {'u': username, 's': state};
  static GroupMember? tryFromJson(Object? j) =>
      j is Map && j['u'] is String && j['s'] is String ? GroupMember(username: j['u'] as String, state: j['s'] as String) : null;
}

/// `invited`: a request waiting for this account to accept. `declined`: the other person said no.
enum ConversationState { joined, invited, declined }

class Conversation {
  Conversation({
    required this.id,
    required this.peer,
    required this.state,
    this.lastSeq = 0,
    this.liveTyping = true,
    ChatSettings? chat,
    this.kind = 'dm',
    this.name,
    this.nameSeq = 0,
    this.creator,
    List<GroupMember>? members,
    this.timerSeconds = 0,
    this.timerSeq = 0,
    this.stale = false,
    this.archiveUntil = 0,
    this.archiveSeq = 0,
    this.recvSeq = 0,
    this.sentDelivered = 0,
    this.sentRead = 0,
    Set<int>? sentSeqs,
    List<ChatMessage>? messages,
    Set<int>? playedVoice,
  })  : sentSeqs = sentSeqs ?? {},
        playedVoice = playedVoice ?? {},
        chat = chat ?? ChatSettings(),
        members = members ?? [],
        messages = [] {
    for (final m in messages ?? const <ChatMessage>[]) {
      addMessage(m);
    }
  }

  final String id;

  /// A 1:1 chat: the other person. A group: the other members' names, comma separated (used
  /// until the group has a name; see [title]).
  String peer;
  ConversationState state;

  /// `dm` or `group`.
  String kind;

  /// The group's name, set by a `meta` control message (highest sequence number wins).
  String? name;
  int nameSeq;

  /// Username of the account that created the group (may remove members); null for 1:1 chats.
  String? creator;

  /// Everyone the server lists, in every state (refreshed on each sync).
  List<GroupMember> members;

  /// Disappearing-message timer set for the whole chat by a `timer` control message (0 = off).
  int timerSeconds;
  int timerSeq;

  bool get isGroup => kind == 'group';

  /// What to show as the chat's name.
  String get title => isGroup ? (name?.isNotEmpty == true ? name! : peer) : peer;

  /// Highest log sequence number processed on this device.
  int lastSeq;

  /// Whether this device sends live-typing frames for this chat. Superseded by
  /// `chat.typingMode` (kept so old stored conversations still load).
  bool liveTyping;

  /// This chat's overrides of the global settings (typing mode, receipts, timer, mute).
  ChatSettings chat;

  /// This device is not (or no longer) a member of the conversation's encryption group, for
  /// example after the account's keys were reset with the recovery key. The history stays
  /// readable (from the archive) but nothing new can be sent or received here.
  bool stale;

  /// Messages up to this sequence number were written before this device joined; they come
  /// from the history archive instead of being decrypted.
  int archiveUntil;

  /// Highest archive entry already imported.
  int archiveSeq;

  /// Highest ordinary message (not a control message) written by someone else that this device
  /// has processed in this chat. It is the watermark this device reports as delivered, and as
  /// read while the chat is open (see app_state_receipts.dart).
  int recvSeq;

  /// The watermarks this device has already sent (they only move forward).
  int sentDelivered;
  int sentRead;

  /// Sequence numbers this device wrote itself and has not yet moved `lastSeq` past. The server
  /// replays them to us; MLS cannot decrypt them, so they are skipped.
  final Set<int> sentSeqs;

  /// Sequence numbers of voice messages this device has finished (or passed 90 % of) playing.
  /// Local to this device's conversation record; never synced.
  final Set<int> playedVoice;

  final List<ChatMessage> messages;
  final Set<int> _seqs = {};

  /// A call started in this chat that is ringing on this device (live, never stored).
  IncomingCall? incomingCall;

  /// Who is typing right now, by username (live, never stored).
  final Map<String, LiveDraft> typers = {};

  /// The first full draft being typed (null when nobody shares one).
  String? get liveDraft {
    for (final t in typers.values) {
      if (!t.indicator && t.text.isNotEmpty) return t.text;
    }
    return null;
  }

  /// Everyone who is typing, whether they share the text or not.
  List<String> get typingNames => typers.keys.toList();

  int unread = 0;

  /// Highest typing-frame sequence seen per sender (frames can arrive out of order).
  final Map<String, int> typingSeqIn = {};

  /// What each other person has confirmed: highest message sequence number delivered to / read
  /// by them. Filled from `rcpt` control messages.
  final Map<String, ({int delivered, int read})> receipts = {};

  ChatMessage? get last => messages.isEmpty ? null : messages.last;

  bool hasSeq(int seq) => _seqs.contains(seq);

  /// Insert in sequence order; ignores a message whose sequence number is already present
  /// (the same message can arrive both through the archive and through the log).
  void addMessage(ChatMessage m) {
    if (!_seqs.add(m.seq)) return;
    if (messages.isEmpty || m.seq > messages.last.seq) {
      messages.add(m);
      return;
    }
    final at = messages.indexWhere((x) => x.seq > m.seq);
    messages.insert(at < 0 ? messages.length : at, m);
  }

  /// Forget the messages held on this device. Their sequence numbers stay known, so the history
  /// archive cannot bring them back in this session. Local only: other devices keep theirs.
  void clearMessages() {
    messages.clear();
    unread = 0;
  }

  Map<String, dynamic> metaJson() => {
        'id': id,
        'peer': peer,
        'state': state.name,
        'lastSeq': lastSeq,
        'liveTyping': liveTyping,
        if (isGroup) 'kind': kind,
        if (name != null) 'name': name,
        if (nameSeq != 0) 'nameSeq': nameSeq,
        if (creator != null) 'creator': creator,
        if (members.isNotEmpty) 'members': [for (final m in members) m.toJson()],
        if (timerSeconds != 0) 'timer': timerSeconds,
        if (timerSeq != 0) 'timerSeq': timerSeq,
        if (receipts.isNotEmpty) 'receipts': {for (final e in receipts.entries) e.key: [e.value.delivered, e.value.read]},
        if (!chat.isDefault) 'chat': chat.toJson(),
        if (recvSeq != 0) 'recv': recvSeq,
        if (sentDelivered != 0) 'sentD': sentDelivered,
        if (sentRead != 0) 'sentR': sentRead,
        'unread': unread,
        'stale': stale,
        'archiveUntil': archiveUntil,
        'archiveSeq': archiveSeq,
        'sent': sentSeqs.toList(),
        if (playedVoice.isNotEmpty) 'played': playedVoice.toList(),
      };

  factory Conversation.fromMeta(Map<String, dynamic> j) => Conversation(
        id: j['id'] as String,
        peer: j['peer'] as String,
        state: ConversationState.values.byName(j['state'] as String),
        lastSeq: j['lastSeq'] as int,
        liveTyping: (j['liveTyping'] as bool?) ?? true,
        chat: _chatSettingsFrom(j),
        kind: (j['kind'] as String?) ?? 'dm',
        name: j['name'] as String?,
        nameSeq: (j['nameSeq'] as int?) ?? 0,
        creator: j['creator'] as String?,
        members: [for (final m in (j['members'] as List?) ?? const []) ?GroupMember.tryFromJson(m)],
        timerSeconds: (j['timer'] as int?) ?? 0,
        timerSeq: (j['timerSeq'] as int?) ?? 0,
        stale: (j['stale'] as bool?) ?? false,
        archiveUntil: (j['archiveUntil'] as int?) ?? 0,
        archiveSeq: (j['archiveSeq'] as int?) ?? 0,
        recvSeq: (j['recv'] as int?) ?? 0,
        sentDelivered: (j['sentD'] as int?) ?? 0,
        sentRead: (j['sentR'] as int?) ?? 0,
        sentSeqs: {...((j['sent'] as List?) ?? const []).cast<int>()},
        playedVoice: {for (final s in (j['played'] as List?) ?? const []) if (s is int) s},
      )
        ..unread = (j['unread'] as int?) ?? 0
        ..receipts.addAll({
          for (final e in ((j['receipts'] as Map?) ?? const {}).entries)
            if (e.value is List && (e.value as List).length == 2)
              e.key as String: (delivered: (e.value as List)[0] as int, read: (e.value as List)[1] as int),
        });

  /// Stored conversations from before typing modes existed: "live typing off" meant the other
  /// person saw nothing but sent messages; it now means the indicator only.
  static ChatSettings _chatSettingsFrom(Map<String, dynamic> j) {
    final chat = ChatSettings.fromJson(j['chat'] as Map<String, dynamic>?);
    if (j['liveTyping'] == false && chat.typingMode == null) chat.typingMode = TypingMode.indicator;
    return chat;
  }
}
