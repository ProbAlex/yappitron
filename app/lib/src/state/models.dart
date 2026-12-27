import 'dart:convert';
import 'dart:typed_data';

import '../audio/voice_limits.dart';
import '../ui/strings/voice.dart';
import '../ui/strings/chat.dart';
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

/// Longest text a message may carry, in UTF-16 units (what Dart's `length` counts). An edit that
/// is longer is cut short by the receiver; the sender refuses it.
const maxMessageChars = 4000;

/// How long after sending a message its author may edit it (the sender's clock, see
/// docs/CORE_API.md).
const editWindow = Duration(seconds: 900);

/// Delivery state of a locally-created message (only used in memory for optimistic sends).
enum MessageSendStatus { sending, sent, failed }

/// Number of sequence numbers per local encrypted message shard (`msgs.$user.$convId.p$page`).
const messagePageSize = 200;

/// Shard page index for a message sequence number.
int messagePageOfSeq(int seq) => seq <= 0 ? 0 : (seq - 1) ~/ messagePageSize;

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
    this.rp,
    this.edited = false,
    this.retracted = false,
    this.pinned = false,
    Map<String, String>? reactions,
    this.localId,
    this.sendStatus = MessageSendStatus.sent,
    this.sendError,
    this.cancelRequested = false,
  }) : reactions = reactions ?? <String, String>{};

  /// Client-assigned correlation id linking an optimistic pending bubble to its confirmed message.
  String? localId;

  /// Delivery state for optimistic sends (`sent` for all confirmed or incoming messages).
  MessageSendStatus sendStatus;

  /// Human-readable error message when [sendStatus] is [MessageSendStatus.failed].
  String? sendError;

  /// Set when the user cancels/undoes a message while it is still sending.
  bool cancelRequested;

  /// Sequence number of the message this one replies to (`rp` in the payload), if any. Only the
  /// number is kept: the app finds the quoted text in its own copy of the chat.
  int? rp;

  /// The text was replaced by an `edit` control (see message_controls.dart).
  bool edited;

  /// The author deleted this message (a `retract` control). Text, attachments, previews and the
  /// reply link are gone; the chat shows a "Message deleted" line in its place.
  bool retracted;

  /// Whether the newest `pin` control for this message pins it. Derived from the conversation's
  /// target controls (see message_controls.dart), never stored on the message itself.
  bool pinned;

  /// Who reacted, by username, with their emoji. One reaction per person.
  Map<String, String> reactions;

  /// Seconds after [time] when this message is deleted on every device (0: it stays). Stamped by
  /// the sender from the chat's timer (`ex` in the encrypted payload).
  final int ex;

  /// When this message expires, or null if it does not.
  DateTime? get expiresAt => ex > 0 ? time.add(Duration(seconds: ex)) : null;

  /// Whether this message has expired by [now].
  bool expiredAt(DateTime now) => ex > 0 && !now.isBefore(time.add(Duration(seconds: ex)));

  /// Username of the author (authenticated by MLS). Empty for messages stored by older versions
  /// (a message this account wrote is given its username when the local store is read).
  String sender;

  /// Set on control messages: `rcpt` (receipt watermarks), `meta` (group name), `timer`
  /// (disappearing messages), `sys` (a line like "ana added bo"; the only kind that is shown).
  /// See docs/CORE_API.md. Null for ordinary messages.
  final String? ctl;

  /// Payload of a control message.
  final Map<String, dynamic>? data;

  bool get isSystem => ctl == 'sys';

  /// Server sequence number (the order of the conversation's log).
  final int seq;

  /// Written by this account (on this device or another of its devices).
  final bool mine;
  final DateTime time;

  /// Replaced by an `edit` control, cleared by a `retract` (see [retracted]).
  String text;
  List<Attachment> attachments;
  List<LinkPreview> previews;

  /// Short description for the chat list and notifications.
  String get summary {
    if (retracted) return ChatStrings.deleted;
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
        if (rp != null) 'rp': rp,
        if (edited) 'ed': true,
        if (retracted) 'rt': true,
        if (reactions.isNotEmpty) 'rx': reactions,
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
        rp: j['rp'] is int && (j['rp'] as int) > 0 ? j['rp'] as int : null,
        edited: j['ed'] == true,
        retracted: j['rt'] == true,
        reactions: _reactionsFromJson(j['rx']),
      );
}

/// The `rp` field of a payload or stored message: the sequence number replied to, or null.
int? replyToFromJson(Object? rp) {
  if (rp is! Map) return null;
  final s = rp['s'];
  return s is int && s > 0 ? s : null;
}

Map<String, String> _reactionsFromJson(Object? j) {
  if (j is! Map) return <String, String>{};
  return {
    for (final e in j.entries)
      if (e.key is String && e.value is String) e.key as String: e.value as String,
  };
}

/// An `edit` control's newest text for one message, from [sender] (see message_controls.dart).
class EditControl {
  EditControl({required this.seq, required this.sender, required this.at, required this.text});
  final int seq;
  final String sender;

  /// The edit's own timestamp (its `ts`), compared with the message's time for the window.
  final DateTime at;
  final String text;

  Map<String, dynamic> toJson() => {'s': seq, 'u': sender, 't': at.millisecondsSinceEpoch, 'b': text};

  static EditControl? tryFromJson(Object? j) {
    if (j is! Map || j['s'] is! int || j['u'] is! String || j['t'] is! int || j['b'] is! String) return null;
    return EditControl(
      seq: j['s'] as int,
      sender: j['u'] as String,
      at: DateTime.fromMillisecondsSinceEpoch(j['t'] as int),
      text: j['b'] as String,
    );
  }
}

/// A `react` control's latest state for one reactor on one message. [emoji] is null when the
/// reaction was removed.
class ReactControl {
  ReactControl({required this.seq, this.emoji});
  final int seq;
  final String? emoji;

  Map<String, dynamic> toJson() => {'s': seq, if (emoji != null) 'e': emoji};

  static ReactControl? tryFromJson(Object? j) {
    if (j is! Map || j['s'] is! int) return null;
    return ReactControl(seq: j['s'] as int, emoji: j['e'] is String ? j['e'] as String : null);
  }
}

/// Everything the message controls (`retract`, `edit`, `react`, `pin`) say about one target
/// message, kept by the target's sequence number so that they apply whichever arrives first.
class TargetControls {
  TargetControls();

  /// Senders who asked to retract the target. It counts only when one of them wrote it.
  final Set<String> retractedBy = {};

  /// Every edit seen, by its own sequence number. Which one applies is decided when the target is
  /// known (the author's newest edit inside the window).
  final Map<int, EditControl> edits = {};

  /// The newest reaction state per reactor.
  final Map<String, ReactControl> reacts = {};

  /// The newest `pin` control's sequence number (0: none seen) and whether it pins the target.
  int pinSeq = 0;
  bool pinned = false;

  bool get isEmpty =>
      retractedBy.isEmpty && edits.isEmpty && reacts.isEmpty && pinSeq == 0;

  Map<String, dynamic> toJson() => {
        if (retractedBy.isNotEmpty) 'r': retractedBy.toList(),
        if (edits.isNotEmpty) 'e': [for (final e in edits.values) e.toJson()],
        if (reacts.isNotEmpty) 'x': {for (final e in reacts.entries) e.key: e.value.toJson()},
        if (pinSeq != 0) 'p': {'s': pinSeq, 'on': pinned},
      };

  factory TargetControls.fromJson(Map<String, dynamic> j) {
    final t = TargetControls();
    for (final r in (j['r'] as List?) ?? const []) {
      if (r is String) t.retractedBy.add(r);
    }
    for (final e in (j['e'] as List?) ?? const []) {
      final edit = EditControl.tryFromJson(e);
      if (edit != null) t.edits[edit.seq] = edit;
    }
    final x = j['x'];
    if (x is Map) {
      for (final e in x.entries) {
        final r = ReactControl.tryFromJson(e.value);
        if (e.key is String && r != null) t.reacts[e.key as String] = r;
      }
    }
    final p = j['p'];
    if (p is Map && p['s'] is int && (p['s'] as int) > 0 && p['on'] is bool) {
      t.pinSeq = p['s'] as int;
      t.pinned = p['on'] as bool;
    }
    return t;
  }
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
    this.sharedAvatarVersion = 0,
    this.stale = false,
    this.archiveUntil = 0,
    this.archiveSeq = 0,
    this.recvSeq = 0,
    this.sentDelivered = 0,
    this.sentRead = 0,
    this.pendingCommitHash,
    Set<int>? decryptFailedSeqs,
    Set<int>? messagePages,
    Set<int>? sentSeqs,
    Set<int>? controlSeqs,
    Map<int, TargetControls>? targetControls,
    List<ChatMessage>? messages,
    Set<int>? playedVoice,
  })  : sentSeqs = sentSeqs ?? {},
        decryptFailedSeqs = decryptFailedSeqs ?? {},
        messagePages = messagePages ?? {},
        playedVoice = playedVoice ?? {},
        controlSeqs = controlSeqs ?? {},
        targetControls = targetControls ?? {},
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

  /// Highest version of this account's own avatar pointer already shared into this chat.
  int sharedAvatarVersion;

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

  /// Digest of an unconfirmed staged MLS commit (if any) so `_fetchMissing` can confirm it if the
  /// server accepted it before a timeout or crash.
  String? pendingCommitHash;

  /// Sequence numbers that failed MLS decryption and should be healed from the history archive
  /// (capped at the latest 30 entries).
  final Set<int> decryptFailedSeqs;

  /// Persisted shard page indices (`msgs.$user.$id.p$page`). Empty means legacy single-blob or no messages.
  final Set<int> messagePages;

  /// In-memory set of shard page indices modified since the last local persistence.
  final Set<int> dirtyPages = {};

  /// In-memory flag indicating a legacy single-blob `msgs.$user.$id` was read and can be deleted
  /// once sharded pages are persisted.
  bool hasLegacyMessagesBlob = false;

  /// Optimistically inserted outgoing messages not yet confirmed by the server (in-memory only).
  final List<ChatMessage> pendingMessages = [];

  final List<ChatMessage> messages;
  final Set<int> _seqs = {};
  final Map<int, ChatMessage> _bySeq = {};
  int _latestOwnSeq = 0;
  DateTime? _earliestExpiry;

  /// Highest sequence number of an ordinary message authored by this account (0 if none).
  int get latestOwnSeq => _latestOwnSeq;

  /// Earliest expiration timestamp among all timed messages currently held in this chat (or null).
  DateTime? get earliestExpiry => _earliestExpiry;

  static const _maxDecryptFailedSeqs = 30;

  void recordDecryptFailure(int seq) {
    decryptFailedSeqs.add(seq);
    if (decryptFailedSeqs.length > _maxDecryptFailedSeqs) {
      final sorted = decryptFailedSeqs.toList()..sort();
      decryptFailedSeqs
        ..clear()
        ..addAll(sorted.sublist(sorted.length - _maxDecryptFailedSeqs));
    }
  }

  void clearDecryptFailure(int seq) {
    decryptFailedSeqs.remove(seq);
  }

  /// Sequence numbers of control messages seen in this chat. Control messages are not stored in
  /// [messages], so this keeps their numbers known and lets controls that target one be rejected
  /// whatever order the controls arrive in.
  final Set<int> controlSeqs;

  /// The retract, edit, react and pin controls seen in this chat, by the sequence number of the
  /// message they are about. Kept and saved, so they apply whether the message arrives before or
  /// after them.
  final Map<int, TargetControls> targetControls;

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

  /// Messages this device was asked to delete for itself ("Delete for me"; see
  /// app_state_message_hide.dart). Local only: other devices keep their copies. Their sequence
  /// numbers stay here, so neither the log nor the archive brings them back.
  final Set<int> hiddenSeqs = {};

  bool isHiddenSeq(int seq) => hiddenSeqs.contains(seq);

  /// Monotonic counter incremented when messages, pins, edits, receipts, reactions, expiry,
  /// members, state, or controls change (never on live typing). Allows UI to memoize
  /// `buildTimeline` / `pinnedMessages` / `chatGallery`.
  int revision = 0;

  /// False while messages are still lazily unloaded from local vault storage.
  bool messagesLoaded = true;

  void touch() {
    revision++;
  }

  void _updateIndexesOnInsert(ChatMessage m) {
    if (m.mine && m.ctl == null && m.seq > _latestOwnSeq) {
      _latestOwnSeq = m.seq;
    }
    final exp = m.expiresAt;
    if (exp != null && (_earliestExpiry == null || exp.isBefore(_earliestExpiry!))) {
      _earliestExpiry = exp;
    }
  }

  void _recomputeDerivedIndexes() {
    var own = 0;
    DateTime? earliest;
    for (final m in messages) {
      if (m.mine && m.ctl == null && m.seq > own) {
        own = m.seq;
      }
      final exp = m.expiresAt;
      if (exp != null && (earliest == null || exp.isBefore(earliest))) {
        earliest = exp;
      }
    }
    _latestOwnSeq = own;
    _earliestExpiry = earliest;
  }

  /// Take one message out of this device for good. Its controls go with it.
  void hideSeq(int seq) {
    hiddenSeqs.add(seq);
    _seqs.add(seq);
    decryptFailedSeqs.remove(seq);
    final removed = _bySeq.remove(seq);
    if (removed != null) {
      messages.removeWhere((m) => m.seq == seq);
      dirtyPages.add(messagePageOfSeq(seq));
      _recomputeDerivedIndexes();
    }
    targetControls.remove(seq);
    revision++;
  }

  /// Insert in sequence order; ignores a message whose sequence number is already present
  /// (the same message can arrive both through the archive and through the log).
  void addMessage(ChatMessage m) {
    if (!_seqs.add(m.seq)) return;
    if (messages.isEmpty || m.seq > messages.last.seq) {
      messages.add(m);
    } else {
      final at = messages.indexWhere((x) => x.seq > m.seq);
      messages.insert(at < 0 ? messages.length : at, m);
    }
    _bySeq[m.seq] = m;
    _project(m);
    _updateIndexesOnInsert(m);
    dirtyPages.add(messagePageOfSeq(m.seq));
    revision++;
  }

  /// Replace an existing message with the same [ChatMessage.seq] (e.g. when healing a decrypt
  /// placeholder from the history archive), or insert it if not yet present.
  void replaceMessage(ChatMessage m) {
    final existing = _bySeq[m.seq];
    if (existing == null) {
      _seqs.remove(m.seq);
      addMessage(m);
      return;
    }
    final idx = messages.indexWhere((x) => x.seq == m.seq);
    if (idx >= 0) {
      messages[idx] = m;
    } else {
      final at = messages.indexWhere((x) => x.seq > m.seq);
      messages.insert(at < 0 ? messages.length : at, m);
    }
    _seqs.add(m.seq);
    _bySeq[m.seq] = m;
    _project(m);
    _recomputeDerivedIndexes();
    dirtyPages.add(messagePageOfSeq(m.seq));
    revision++;
  }

  /// Remove all messages matching [test], updating O(1) lookup and derived indices.
  void removeMessagesWhere(bool Function(ChatMessage) test) {
    var removedAny = false;
    messages.removeWhere((m) {
      if (!test(m)) return false;
      _bySeq.remove(m.seq);
      dirtyPages.add(messagePageOfSeq(m.seq));
      removedAny = true;
      return true;
    });
    if (removedAny) {
      _recomputeDerivedIndexes();
      revision++;
    }
  }

  /// The message with this sequence number, if it is held here. O(1).
  ChatMessage? messageAt(int seq) => _bySeq[seq];

  /// Pinned messages still here: not retracted, not expired, newest first.
  List<ChatMessage> get pinnedMessages {
    final now = DateTime.now();
    final pins = [
      for (final m in messages)
        if (m.pinned && m.ctl == null && !m.retracted && !m.expiredAt(now)) m,
    ];
    pins.sort((a, b) {
      final byTime = b.time.compareTo(a.time);
      return byTime != 0 ? byTime : b.seq.compareTo(a.seq);
    });
    return pins;
  }

  /// A `retract` from [by] about the message [seq]. Applies only if [by] wrote that message.
  void recordRetract(int seq, String by) {
    _controlsFor(seq).retractedBy.add(by);
    final m = messageAt(seq);
    if (m != null) {
      _project(m);
      dirtyPages.add(messagePageOfSeq(seq));
    }
    revision++;
  }

  /// An `edit` control [controlSeq] from [by], sent at [at], about [seq].
  void recordEdit(int seq, {required int controlSeq, required String by, required DateTime at, required String text}) {
    _controlsFor(seq).edits[controlSeq] = EditControl(seq: controlSeq, sender: by, at: at, text: text);
    final m = messageAt(seq);
    if (m != null) {
      _project(m);
      dirtyPages.add(messagePageOfSeq(seq));
    }
    revision++;
  }

  /// A `react` control [controlSeq] from [by] about [seq]; [emoji] null removes the reaction. Only
  /// the newest control per reactor counts, so a control that arrives late and is older is dropped.
  void recordReact(int seq, {required int controlSeq, required String by, String? emoji}) {
    final tc = _controlsFor(seq);
    final cur = tc.reacts[by];
    if (cur == null || controlSeq > cur.seq) {
      tc.reacts[by] = ReactControl(seq: controlSeq, emoji: emoji);
    }
    final m = messageAt(seq);
    if (m != null) {
      _project(m);
      dirtyPages.add(messagePageOfSeq(seq));
    }
    revision++;
  }

  /// A `pin` control [controlSeq] about [seq]. The highest control sequence number wins, so a
  /// late older control cannot undo a newer one.
  void recordPin(int seq, {required int controlSeq, required bool on}) {
    final tc = _controlsFor(seq);
    if (controlSeq > tc.pinSeq) {
      tc.pinSeq = controlSeq;
      tc.pinned = on;
    }
    final m = messageAt(seq);
    if (m != null) {
      _project(m);
      dirtyPages.add(messagePageOfSeq(seq));
    }
    revision++;
  }

  TargetControls _controlsFor(int seq) => targetControls.putIfAbsent(seq, TargetControls.new);

  /// Show the controls seen so far on [m]. Safe to run again: the result depends only on the
  /// stored controls, not on the order they came in.
  void _project(ChatMessage m) {
    if (m.ctl != null) return;
    final tc = targetControls[m.seq];
    if (tc == null) return;
    if (m.sender.isNotEmpty && tc.retractedBy.contains(m.sender)) {
      m.retracted = true;
    }
    if (m.retracted) {
      m.text = '';
      m.attachments = const [];
      m.previews = const [];
      m.rp = null;
      m.edited = false;
      m.pinned = false;
      m.reactions = <String, String>{};
      // A deleted message can never be pinned: clear the stored pin state too.
      tc.pinned = false;
      tc.pinSeq = 0;
      return;
    }
    // The author's newest edit inside the window wins. Nobody else may edit the message.
    EditControl? best;
    if (m.sender.isNotEmpty) {
      for (final e in tc.edits.values) {
        if (e.sender != m.sender) continue;
        if (e.at.difference(m.time) > editWindow) continue;
        if (e.text.isEmpty && m.attachments.isEmpty) continue;
        if (best == null || e.seq > best.seq) best = e;
      }
    }
    if (best != null) {
      m.text = best.text;
      m.previews = const [];
      m.edited = true;
    }
    m.reactions = {
      for (final e in tc.reacts.entries)
        if (e.value.emoji != null) e.key: e.value.emoji!,
    };
    m.pinned = tc.pinSeq > 0 && tc.pinned;
  }

  /// Forget the messages held on this device. Their sequence numbers stay known, so the history
  /// archive cannot bring them back in this session. Local only: other devices keep theirs.
  void clearMessages() {
    dirtyPages.addAll(messagePages);
    for (final m in messages) {
      dirtyPages.add(messagePageOfSeq(m.seq));
    }
    messages.clear();
    _bySeq.clear();
    _latestOwnSeq = 0;
    _earliestExpiry = null;
    unread = 0;
    revision++;
  }

  /// Remove the messages up to [seq] (a deleted chat's history). Their sequence numbers are kept
  /// known, so they cannot come back from the log or the archive.
  void dropMessagesUpTo(int seq) {
    removeMessagesWhere((m) => m.seq <= seq);
    if (messages.isEmpty) unread = 0;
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
        if (sharedAvatarVersion != 0) 'av': sharedAvatarVersion,
        if (receipts.isNotEmpty) 'receipts': {for (final e in receipts.entries) e.key: [e.value.delivered, e.value.read]},
        if (!chat.isDefault) 'chat': chat.toJson(),
        if (recvSeq != 0) 'recv': recvSeq,
        if (sentDelivered != 0) 'sentD': sentDelivered,
        if (sentRead != 0) 'sentR': sentRead,
        if (pendingCommitHash != null) 'pch': pendingCommitHash,
        if (decryptFailedSeqs.isNotEmpty) 'dfs': (decryptFailedSeqs.toList()..sort()),
        if (messagePages.isNotEmpty) 'mp': (messagePages.toList()..sort()),
        'unread': unread,
        'stale': stale,
        'archiveUntil': archiveUntil,
        'archiveSeq': archiveSeq,
        'sent': sentSeqs.toList(),
        if (controlSeqs.isNotEmpty) 'controlSeqs': controlSeqs.toList(),
        if (hiddenSeqs.isNotEmpty) 'hid': hiddenSeqs.toList(),
        if (playedVoice.isNotEmpty) 'played': playedVoice.toList(),
        if (targetControls.isNotEmpty)
          'mc': {for (final e in targetControls.entries) '${e.key}': e.value.toJson()},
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
        sharedAvatarVersion: j['av'] is int && (j['av'] as int) > 0 ? j['av'] as int : 0,
        stale: (j['stale'] as bool?) ?? false,
        archiveUntil: (j['archiveUntil'] as int?) ?? 0,
        archiveSeq: (j['archiveSeq'] as int?) ?? 0,
        recvSeq: (j['recv'] as int?) ?? 0,
        sentDelivered: (j['sentD'] as int?) ?? 0,
        sentRead: (j['sentR'] as int?) ?? 0,
        pendingCommitHash: j['pch'] is String ? j['pch'] as String : null,
        decryptFailedSeqs: {
          for (final s in (j['dfs'] as List?) ?? const [])
            if (s is int) s,
        },
        messagePages: {
          for (final p in (j['mp'] as List?) ?? const [])
            if (p is int && p >= 0) p,
        },
        sentSeqs: {...((j['sent'] as List?) ?? const []).cast<int>()},
        playedVoice: {for (final s in (j['played'] as List?) ?? const []) if (s is int) s},
        targetControls: {
          for (final e in ((j['mc'] as Map?) ?? const {}).entries)
            if (int.tryParse(e.key as String) != null && e.value is Map)
              int.parse(e.key as String): TargetControls.fromJson(Map<String, dynamic>.from(e.value as Map)),
        },
      )
        ..unread = (j['unread'] as int?) ?? 0
        ..controlSeqs.addAll({
          for (final s in (j['controlSeqs'] as List?) ?? const [])
            if (s is int) s,
        })
        ..hiddenSeqs.addAll(((j['hid'] as List?) ?? const []).cast<int>())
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
