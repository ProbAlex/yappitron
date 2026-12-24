// Message-level controls: `retract`, `edit`, `react` and `pin` (docs/V3_PLAN.md section 10.1). Pure logic,
// with no server and no core: the handler checks what a peer sent, records it on the conversation
// and shows it on the target. A peer's message is untrusted input, so anything malformed is ignored.
//
// Every control is applied through [Conversation.recordRetract] and friends, which keep the state
// per target. That makes the result the same whatever the order of arrival, and whether a control
// comes from the log, from the archive or twice.

import 'models.dart';

/// Longest emoji accepted in a `react` control, in UTF-16 units.
const maxReactionUnits = 16;

/// Apply a `retract`, `edit`, `react` or `pin` control [m] to [c]. Returns the blob ids of
/// attachments that the retraction removed from the target, so the caller can drop them from its
/// cache. Anything else (another kind, a bad payload, an unknown author) changes nothing.
List<String> applyMessageControl(Conversation c, ChatMessage m) {
  if (m.ctl != null) {
    // Every control message's own sequence number is a control, not an ordinary message.
    if (m.seq > 0) c.controlSeqs.add(m.seq);
    // Controls that arrived earlier and targeted this sequence number can never apply.
    c.targetControls.remove(m.seq);
  }
  final ctl = m.ctl;
  if (ctl != 'retract' && ctl != 'edit' && ctl != 'react' && ctl != 'pin') {
    return const [];
  }
  final d = m.data;
  if (d == null || m.sender.isEmpty) return const [];
  final t = d['t'];
  if (t is! int || t <= 0) return const [];
  switch (ctl) {
    case 'retract':
      final target = c.messageAt(t);
      final gone =
          target != null && target.ctl == null && target.sender == m.sender
          ? [
              ...target.attachments.map((a) => a.id),
              for (final p in target.previews)
                if (p.image != null) p.image!.id,
            ]
          : const <String>[];
      c.recordRetract(t, m.sender);
      return gone;
    case 'edit':
      final b = d['b'];
      if (b is! String) return const [];
      c.recordEdit(
        t,
        controlSeq: m.seq,
        by: m.sender,
        at: m.time,
        text: _cap(b),
      );
      return const [];
    case 'react':
      final on = d['on'];
      if (on is! bool) return const [];
      if (on) {
        final e = d['e'];
        if (e is! String || !isReactionEmoji(e)) return const [];
        c.recordReact(t, controlSeq: m.seq, by: m.sender, emoji: e);
      } else {
        c.recordReact(t, controlSeq: m.seq, by: m.sender);
      }
      return const [];
    case 'pin':
      final on = d['on'];
      if (on is! bool) return const [];
      // Only ordinary messages can be pinned; a control message is never a target. Controls are
      // not kept as messages, so use the recorded control sequence numbers as well.
      final target = c.messageAt(t);
      if (c.controlSeqs.contains(t) || (target != null && target.ctl != null)) {
        return const [];
      }
      c.recordPin(t, controlSeq: m.seq, on: on);
      return const [];
  }
  return const [];
}

/// Whether [e] can be a reaction: one emoji, not empty, at most [maxReactionUnits] UTF-16 units,
/// and no whitespace or control characters.
bool isReactionEmoji(String e) {
  if (e.isEmpty || e.length > maxReactionUnits) return false;
  return !e.runes.any((r) => r <= 0x20 || (r >= 0x7f && r <= 0x9f));
}

/// [s] cut to [maxMessageChars] units without splitting a surrogate pair.
String _cap(String s) {
  if (s.length <= maxMessageChars) return s;
  var end = maxMessageChars;
  if (_isHighSurrogate(s.codeUnitAt(end - 1))) end--;
  return s.substring(0, end);
}

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;
