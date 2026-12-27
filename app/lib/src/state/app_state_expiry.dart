// Disappearing messages: the chat's timer, the `ex` stamp on what I send, deleting what has expired
// (memory, local store, the history archive, the attachments I sent), and pruning the server log
// up to the last message that is gone. Part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

/// Test-only clock change: every timer is multiplied by this (the smallest timer the UI offers is an
/// hour; the native end-to-end test uses 1/3600 so that a message expires in one second).
abstract final class ExpiryDebug {
  static double timerScale = 1;
}

/// The highest pruned boundary sent for each chat (in memory; a restart asks again).
final _prunedUpto = Expando<int>('prunedUpto');

/// Largest timer the settings offer (4 weeks), in seconds. Stored values above it are clamped.
const maxTimerSeconds = 2419200;

/// The `ex` a message carries for a timer of [timerSeconds] (0 when the timer is off).
int stampFor(int timerSeconds, {double scale = 1}) {
  if (timerSeconds <= 0) return 0;
  return (timerSeconds * scale).round().clamp(1, maxTimerSeconds);
}

/// The agreed timer: a `timer` control message changes it when its sequence number is the highest
/// seen so far (control messages can arrive out of order, and twice).
void applyTimerControl(Conversation c, int seq, Map<String, dynamic> data) {
  if (seq > c.timerSeq && data['s'] is int) {
    c.timerSeconds = (data['s'] as int).clamp(0, maxTimerSeconds);
    c.timerSeq = seq;
  }
}

/// The highest sequence number pruning may delete: one below the first ordinary message that has
/// not expired by [now] (it is still on its way out, or will never expire). Control messages and
/// "sys" lines do not hold it back. With no such message, everything processed so far.
int pruneBoundary(Iterable<ChatMessage> messages, int lastSeq, DateTime now) {
  for (final m in messages) {
    if (m.ctl == null && !m.expiredAt(now)) return m.seq - 1;
  }
  return lastSeq;
}

extension YapAppExpiry on YapApp {
  // ------------------------------------------------------------- the timer

  /// The timer that applies to [c] now, in seconds (0: off). The agreed timer (highest `timer`
  /// control message) wins; a chat without one uses this device's choice for the chat, else the
  /// default for new chats.
  int timerSecondsFor(Conversation c) {
    final s = c.timerSeq > 0 ? c.timerSeconds : settings.timerFor(c.chat);
    return s.clamp(0, maxTimerSeconds);
  }

  /// The `ex` value stamped on a message sent in [c] now (0: none).
  int _exFor(Conversation c) => stampFor(timerSecondsFor(c), scale: ExpiryDebug.timerScale);

  /// Change the timer of [c] for everyone in it. Sends the agreed timer and a line in the chat
  /// (this is what the chat settings sheet calls). Only mutates the local per-chat override after
  /// the encrypted control message succeeds.
  Future<void> setChatTimer(Conversation c, int seconds) async {
    final s = seconds.clamp(0, maxTimerSeconds);
    if (!(c.timerSeq > 0 && c.timerSeconds == s)) {
      await _send(c, ctl: 'timer', data: {'s': s});
      final who = username ?? '';
      await _send(
        c,
        ctl: 'sys',
        body: s == 0 ? TimerStrings.turnedOff(who) : TimerStrings.turnedOn(who, TimerStrings.label(s)),
      );
    }
    c.chat.disappearAfterSeconds = s;
    c.touch();
    await _saveConvs();
    _notifyStateChange(mlsChanged: false);
  }

  // ------------------------------------------------------------- deleting

  /// Sequence numbers of the last `c.unread` unread incoming ordinary messages in [c].
  /// Used when expiring or hiding messages so already-read messages never decrement `c.unread`.
  Set<int> _unreadIncomingSeqs(Conversation c) {
    if (c.unread <= 0) return const {};
    final out = <int>{};
    for (var i = c.messages.length - 1; i >= 0 && out.length < c.unread; i--) {
      final m = c.messages[i];
      if (!m.mine && m.ctl == null && !isHiddenFromBlocked(m)) {
        out.add(m.seq);
      }
    }
    return out;
  }

  /// Delete what has expired, prune the log where it is safe, and wake up again for the next
  /// expiry. Called on start, on every reconnect, when a timed message arrives or is sent, and
  /// when the next scheduled expiry arrives.
  Future<void> _sweepExpired() async {
    if (_disposed || phase != Phase.signedIn) return;
    final now = DateTime.now();
    final purged = <({Conversation chat, List<ChatMessage> gone})>[];
    for (final c in _convs.values.toList()) {
      final gone = [
        for (final m in c.messages)
          if (m.expiredAt(now)) m,
      ];
      if (gone.isEmpty) continue;
      _removeExpired(c, gone);
      purged.add((chat: c, gone: gone));
    }
    _armExpiry();
    try {
      for (final p in purged) {
        await _deleteExpiredRemote(p.chat, p.gone);
      }
      for (final c in _convs.values.toList()) {
        await _pruneLog(c, now, purged: purged.any((p) => identical(p.chat, c)));
      }
    } catch (e, st) {
      // Storage or network trouble: reported, and the next sweep tries again.
      onBackgroundError?.call(e, st);
    }
    _armExpiry();
  }

  /// Take [gone] out of the chat in memory. The seq numbers stay known, so the archive cannot bring
  /// them back this session.
  void _removeExpired(Conversation c, List<ChatMessage> gone) {
    final seqs = {for (final m in gone) m.seq};
    final unreadSeqs = _unreadIncomingSeqs(c);
    var unreadGone = 0;
    for (final m in gone) {
      if (unreadSeqs.contains(m.seq)) unreadGone++;
      for (final a in [...m.attachments, for (final p in m.previews) ?p.image]) {
        _forgetCachedBlob(a.id);
        if (m.mine) unawaited(api.deleteBlob(a.id).catchError((Object _) {}));
      }
    }
    c.removeMessagesWhere((m) => seqs.contains(m.seq));
    // Their message controls (retract, edit, react) go too: an expired seq is never shown again.
    for (final s in seqs) {
      c.targetControls.remove(s);
      c.clearDecryptFailure(s);
    }
    if (unreadGone > 0) c.unread = (c.unread - unreadGone).clamp(0, 1 << 30);
    c.touch();
    _archiveQueue.removeWhere((e) => e.conv == c.id && seqs.contains(e.message.seq));
    _notifyStateChange(mlsChanged: false);
  }

  /// Tests only: run an immediate expiry sweep (without waiting on wall timers).
  @visibleForTesting
  Future<void> debugSweepExpired() => _sweepExpired();

  /// The archive rows of [gone] on the server, then the local store.
  Future<void> _deleteExpiredRemote(Conversation c, List<ChatMessage> gone) async {
    final list = [for (final m in gone) m.seq];
    for (var i = 0; i < list.length; i += 500) {
      final chunk = list.sublist(i, (i + 500).clamp(0, list.length));
      try {
        await api.deleteArchive(c.id, chunk);
      } on ApiException {
        // Left on the server: a new device drops expired entries when it reads them.
      }
    }
    await _saveMessages(c);
    await _saveConvs();
  }

  void _forgetCachedBlob(String id) {
    final hit = _blobCache.remove(id);
    if (hit != null) _blobCacheBytes -= hit.length;
  }

  // -------------------------------------------------------------- pruning

  int _pruneBoundary(Conversation c, DateTime now) => pruneBoundary(c.messages, c.lastSeq, now);

  /// Ask the server to prune up to the boundary, once per boundary (and after anything expired).
  /// A refusal (4xx) or no connection is quietly ignored: the next sweep asks again.
  Future<void> _pruneLog(Conversation c, DateTime now, {required bool purged}) async {
    if (c.stale || c.state != ConversationState.joined) return;
    if (!purged && timerSecondsFor(c) <= 0) return;
    final upto = _pruneBoundary(c, now);
    if (upto <= 0 || (!purged && _prunedUpto[c] == upto)) return;
    try {
      await api.prune(c.id, upto);
      _prunedUpto[c] = upto;
    } on ApiException {
      // Refused or offline: ignored (see above).
    }
  }

  // ------------------------------------------------------------ scheduling

  /// Wake up at the next expiry (capped at 30 seconds), ONLY when at least one timed message exists.
  /// Runs in O(conversations) using each conversation's incrementally tracked [Conversation.earliestExpiry].
  void _armExpiry() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    if (_disposed || phase != Phase.signedIn) return;
    final now = DateTime.now();
    Duration? shortest;
    for (final c in _convs.values) {
      final at = c.earliestExpiry;
      if (at == null) continue;
      final left = at.difference(now);
      final wait = left <= Duration.zero ? const Duration(seconds: 1) : left;
      if (shortest == null || wait < shortest) shortest = wait;
    }
    if (shortest == null) return;
    const maxWait = Duration(seconds: 30);
    _expiryTimer = Timer(shortest > maxWait ? maxWait : shortest, () => unawaited(_sweepExpired()));
  }

  /// Whether an incoming or archived message is already past its timer (then it is dropped).
  bool _alreadyExpired(ChatMessage m) => m.expiredAt(DateTime.now());
}
