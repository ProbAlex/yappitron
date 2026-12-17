// Live typing: part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppTyping on YapApp {
  // ---------------------------------------------------------- live typing

  void _handleTyping(String convId, String frameB64) {
    final c = _convs[convId];
    if (c == null || c.stale || c.state != ConversationState.joined) return;
    try {
      final o = core.typingOpen(_device!, uuidBytes(convId), b64d(frameB64));
      // Frames can arrive out of order; a sender restart resets the counter, hence the slack.
      if (o.seq <= c.typingSeqIn && c.typingSeqIn - o.seq < 1000) return;
      c.typingSeqIn = o.seq;
      c.liveDraft = o.text.isEmpty ? null : o.text;
      _draftExpiry[convId]?.cancel();
      if (c.liveDraft != null) {
        _draftExpiry[convId] = Timer(_typingExpiry, () {
          c.liveDraft = null;
          notifyListeners();
        });
      }
      notifyListeners();
    } on CoreException {
      // A frame from another epoch, or garbage: drop it.
    }
  }

  /// Called on every edit of the composer. Frames are batched every 200 ms.
  void onDraftChanged(Conversation c, String text) {
    if (!c.liveTyping || c.stale || c.state != ConversationState.joined || _rt == null) return;
    final d = _drafts.putIfAbsent(c.id, _OutgoingDraft.new);
    d.pending = text;
    d.timer ??= Timer(_typingBatch, () => _flushDraft(c));
  }

  void _flushDraft(Conversation c) {
    final d = _drafts[c.id];
    if (d == null) return;
    d.timer = null;
    if (d.pending == d.lastSent || _device == null) return;
    d.lastSent = d.pending;
    try {
      final frame = core.typingSeal(_device!, uuidBytes(c.id), d.seq++, d.pending);
      _rt?.sendTyping(c.id, b64e(frame));
    } on CoreException {
      // Not in the group (yet); skip.
    }
  }

  /// Tell the other side the draft is gone (sent or cleared) right away.
  void clearDraft(Conversation c) {
    final d = _drafts[c.id];
    d?.timer?.cancel();
    d?.timer = null;
    d?.pending = '';
    if (d != null && d.lastSent.isNotEmpty) _flushDraft(c);
  }

  Future<void> setLiveTyping(Conversation c, bool on) async {
    c.liveTyping = on;
    if (!on) clearDraft(c);
    await _saveConvs();
    notifyListeners();
  }
}
