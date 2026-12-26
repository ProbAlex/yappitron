// Live typing: part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

extension YapAppTyping on YapApp {
  // ---------------------------------------------------------- live typing

  void _handleTyping(String convId, String frameB64) {
    final c = _convs[convId];
    if (c == null || c.stale || c.state != ConversationState.joined) return;
    try {
      final o = core.typingOpen(_device!, uuidBytes(convId), b64d(frameB64));
      // The sender is authenticated by the frame's signature, not claimed by it.
      final who = o.sender.split('/').first;
      if (who == username) return; // another device of mine
      // Key incoming typing sequences by full `username/device-id` so multiple devices of the
      // same peer never drop each other's frames.
      final deviceKey = o.sender;
      final last = c.typingSeqIn[deviceKey] ?? -1;
      if (o.seq <= last && last - o.seq < 1000) return;
      c.typingSeqIn[deviceKey] = o.seq;
      final key = '$convId/$who';
      _draftExpiry[key]?.cancel();
      final indicator = o.mode == typingModeIndicator;
      if (!indicator && o.text.isEmpty) {
        c.typers.remove(who);
      } else {
        c.typers[who] = LiveDraft(sender: who, text: o.text, indicator: indicator, seq: o.seq);
        _draftExpiry[key] = Timer(_typingExpiry, () {
          _draftExpiry.remove(key);
          c.typers.remove(who);
          // Clear this sender's typing sequence counters on idle expiry so restarting/reloading
          // an app (which resets outgoing seq to 0) never drops the next 51 typing bursts.
          c.typingSeqIn.removeWhere((k, _) => k == deviceKey || k == who || k.startsWith('$who/'));
          _notifyTypingOnly({convId});
        });
      }
      _notifyTypingChanged(convId);
    } on CoreException {
      // A frame from another epoch, a forged sender, or garbage: drop it.
    }
  }

  /// Tests only: apply an incoming typing frame the way the sync queue does.
  @visibleForTesting
  void debugHandleTyping(String convId, String frameB64) => _handleTyping(convId, frameB64);

  /// Tells the UI about incoming typing at most once per [_typingNotifyGap], with a trailing
  /// notification so the final preview text is never dropped. Uses scoped typing-only updates so
  /// message lists, call overlays, lock gates and the chat list do not rebuild on every keystroke.
  void _notifyTypingChanged(String convId) {
    if (_disposed) return;
    _typingDirtyConvs.add(convId);
    if (_typingNotifyTimer != null) {
      _typingNotifyPending = true;
      return;
    }
    final dirty = Set<String>.of(_typingDirtyConvs);
    _typingDirtyConvs.clear();
    _notifyTypingOnly(dirty);
    _typingNotifyTimer = Timer(_typingNotifyGap, _typingGapElapsed);
  }

  void _typingGapElapsed() {
    _typingNotifyTimer = null;
    if (_disposed || !_typingNotifyPending) return;
    _typingNotifyPending = false;
    final dirty = Set<String>.of(_typingDirtyConvs);
    _typingDirtyConvs.clear();
    if (dirty.isEmpty) return;
    _notifyTypingOnly(dirty);
    _typingNotifyTimer = Timer(_typingNotifyGap, _typingGapElapsed);
  }

  /// What this device sends while typing in [c]: the chat's own choice, else the global one.
  TypingMode typingModeFor(Conversation c) => settings.typingFor(c.chat);

  /// Called on every edit of the composer. Frames are batched every 200 ms.
  void onDraftChanged(Conversation c, String text) {
    if (typingModeFor(c) == TypingMode.off || c.stale || c.state != ConversationState.joined || _rt == null) return;
    final d = _drafts.putIfAbsent(c.id, _OutgoingDraft.new);
    d.pending = text;
    d.timer ??= Timer(_typingBatch, () => _flushDraft(c));
  }

  void _flushDraft(Conversation c) {
    final d = _drafts[c.id];
    if (d == null) return;
    d.timer = null;
    if (d.pending == d.lastSent || _device == null) return;
    final mode = typingModeFor(c);
    if (mode == TypingMode.off) {
      d.lastSent = d.pending;
      return;
    }
    final now = DateTime.now();
    final clearing = d.pending.isEmpty;
    // An indicator says nothing about the text, so it only needs refreshing now and then.
    if (mode == TypingMode.indicator && !clearing && d.lastFrameAt != null && now.difference(d.lastFrameAt!) < _indicatorRefresh) {
      d.timer = Timer(_indicatorRefresh - now.difference(d.lastFrameAt!), () => _flushDraft(c));
      return;
    }
    d.lastSent = d.pending;
    d.lastFrameAt = now;
    try {
      // Clearing is always a (preview) frame with no text: it removes the sender's entry.
      final frame = core.typingSeal(_device!, uuidBytes(c.id), d.seq++, mode == TypingMode.preview || clearing ? d.pending : '',
          mode: mode == TypingMode.indicator && !clearing ? typingModeIndicator : typingModePreview);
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

  /// Choose what this chat shares while I type; null follows the global setting.
  Future<void> setTypingMode(Conversation c, TypingMode? mode) async {
    c.chat.typingMode = mode;
    c.touch();
    if (mode == TypingMode.off) clearDraft(c);
    await _saveConvs();
    _notifyStateChange(mlsChanged: false);
  }

  /// The old on/off switch: off now means "indicator only" (people still see that I am typing).
  Future<void> setLiveTyping(Conversation c, bool on) =>
      setTypingMode(c, on ? TypingMode.preview : TypingMode.indicator);
}
