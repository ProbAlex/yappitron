// Control messages: part of [YapApp] (see app_state.dart).
//
// A control message is an ordinary encrypted message whose payload carries `ctl` and `cd`. The
// server cannot tell it from chat. See docs/CORE_API.md for the list:
//   rcpt   {d: N, r: M}   delivered up to N, read up to M (cumulative watermarks)
//   meta   {n: name}      the group's name (highest sequence number wins)
//   timer  {s: seconds}   disappearing-message timer for the chat (highest sequence number wins)
//   sys    {e, u}         a line shown in the chat; its text is already written (body)
//   retract {t}           the author deletes message t (message_controls.dart, docs/CORE_API.md)
//   react   {t, e, on}    a reaction to message t (one per person)
//   edit    {t, b}        the author's new text for message t
//   pin     {t, on}       any member pins or unpins message t (highest sequence number wins)

part of 'app_state.dart';

extension YapAppControl on YapApp {
  /// Apply a control message received from the log or the archive, or sent by this device.
  /// Must be safe to apply twice (a message can arrive through the log and the archive).
  /// [live]: the message arrived while this device is connected (not while it catches up); only
  /// live call rings are shown (see app_state_calls.dart).
  void _applyControl(Conversation c, ChatMessage m, {bool live = false}) {
    if (m.ctl != null) {
      if (m.seq > 0) c.controlSeqs.add(m.seq);
      // Pin or other state that arrived earlier for this sequence number is now known to target
      // a control message, never an ordinary one: drop it.
      c.targetControls.remove(m.seq);
    }
    final d = m.data ?? const <String, dynamic>{};
    switch (m.ctl) {
      case 'rcpt':
        _onReceipt(c, m.sender, d);
      case 'call':
        callsOnControl(c, m, live: live);
      case 'meta':
        if (m.seq > c.nameSeq && d['n'] is String) {
          final n = (d['n'] as String).trim();
          c.name = n.isEmpty ? null : (n.length > 64 ? n.substring(0, 64) : n);
          c.nameSeq = m.seq;
          c.touch();
        }
      case 'timer':
        final prevSeq = c.timerSeq;
        applyTimerControl(c, m.seq, d);
        if (c.timerSeq != prevSeq) c.touch();
      case 'sys':
        break;
      case 'retract' || 'react' || 'edit' || 'pin':
        // Attachments a retraction removed: their cached bytes go too.
        for (final id in applyMessageControl(c, m)) {
          _forgetCachedBlob(id);
        }
      case 'avatar':
        _onAvatarControl(m.sender, d);
      default:
        // A kind from a newer app: ignored.
        break;
    }
  }

  void _onReceipt(Conversation c, String who, Map<String, dynamic> d) {
    if (who.isEmpty || who == username) return;
    final cur = c.receipts[who] ?? (delivered: 0, read: 0);
    final delivered = d['d'] is int ? d['d'] as int : 0;
    final read = d['r'] is int ? d['r'] as int : 0;
    final nextD = delivered > cur.delivered ? delivered : cur.delivered;
    final nextR = read > cur.read ? read : cur.read;
    if (nextD == cur.delivered && nextR == cur.read) return;
    // Watermarks only move forward.
    c.receipts[who] = (delivered: nextD, read: nextR);
    c.touch();
  }
}
