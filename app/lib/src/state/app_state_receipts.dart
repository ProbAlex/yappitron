// Sending read and delivered receipts: part of [YapApp] (see app_state.dart). The decisions are in
// receipt_policy.dart; this file only decides when to ask.

part of 'app_state.dart';

extension YapAppReceipts on YapApp {
  /// An ordinary message from someone else was processed on this device (live or from the log,
  /// never from the history archive). Called from _applyEntry.
  void _noteIncoming(Conversation c, int seq) {
    if (seq > c.recvSeq) c.recvSeq = seq;
    scheduleReceipts(c);
  }

  /// Check soon whether a receipt is due for [c]. Cheap to call often: it sends only what moved
  /// forward, and nothing for requests, declined or stale chats.
  void scheduleReceipts(Conversation c) {
    _receiptTimer.schedule(
      c.id,
      () => unawaited(_enqueue(() => _flushReceipts(c.id))),
    );
  }

  Future<void> _flushReceipts(String convId) async {
    final c = _convs[convId];
    if (c == null ||
        phase != Phase.signedIn ||
        _deviceState != DeviceState.approved ||
        _device == null) {
      return;
    }
    final plan = planReceipts(
      recvSeq: c.recvSeq,
      sentDelivered: c.sentDelivered,
      sentRead: c.sentRead,
      joined: c.state == ConversationState.joined,
      stale: c.stale,
      wantDelivered: settings.deliveredFor(c.chat),
      wantRead:
          foreground && openConversationId == c.id && settings.readFor(c.chat),
    );
    if (plan == null) return;
    await _send(c, ctl: 'rcpt', data: plan.data);
    // Only after the post succeeded: a failed send is retried by the next trigger.
    if (plan.delivered > c.sentDelivered) c.sentDelivered = plan.delivered;
    if ((plan.read ?? 0) > c.sentRead) c.sentRead = plan.read!;
    await _saveConvs();
  }

  /// The app moved to or from the foreground. Coming back to an open chat reads it.
  void setForeground(bool on) {
    if (foreground == on) return;
    foreground = on;
    final id = openConversationId;
    final c = id == null ? null : _convs[id];
    if (on && c != null) scheduleReceipts(c);
  }

  /// This chat's receipt toggles (null follows the global setting). Only changes what this
  /// device sends.
  Future<void> setChatReceipts(
    Conversation c, {
    required bool? delivered,
    required bool? read,
  }) async {
    c.chat.sendDelivered = delivered;
    c.chat.sendRead = read;
    await _saveConvs();
    notifyListeners();
    scheduleReceipts(c);
  }
}
