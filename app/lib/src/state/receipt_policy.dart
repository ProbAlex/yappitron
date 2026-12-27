// Read and delivered receipts, as plain decisions with no app state in them, so they can be
// tested directly. The app applies them in app_state_receipts.dart. The wire format is the
// `rcpt` control message in docs/CORE_API.md (Encrypted message payload and controls).
//
// Two watermarks per chat, both cumulative ("everything up to N"):
//   d  delivered: I have processed every ordinary message up to N that someone else wrote.
//   r  read:      the chat was open and the app in the foreground when I processed up to N.
// Each one is only sent when it moves forward, and only for a joined, non-stale chat.

import 'dart:async';

import 'models.dart';

/// What to put in one `rcpt` message. [read] is null for a delivered-only message.
class ReceiptPlan {
  const ReceiptPlan({required this.delivered, this.read});

  final int delivered;
  final int? read;

  /// The message payload. The body stays empty (see [ChatMessage]).
  Map<String, dynamic> get data => {
    'd': delivered,
    if (read != null) 'r': read,
  };
}

/// The receipt to send for one chat right now, or null when there is nothing new to say.
///
/// Reading also tells the other person that the message arrived, so a read receipt always carries
/// the delivered watermark too (the settings help text says so). With read receipts on, the read
/// watermark is the one that matters: it is sent when it moves forward, and [wantRead] is only
/// true while the chat is open in the foreground.
ReceiptPlan? planReceipts({
  required int recvSeq,
  required int sentDelivered,
  required int sentRead,
  required bool joined,
  required bool stale,
  required bool wantDelivered,
  required bool wantRead,
}) {
  // A request nobody accepted, a declined chat, or one this device can no longer write to:
  // nothing leaves this device.
  if (!joined || stale || recvSeq <= 0) {
    return null;
  }
  if (wantRead && recvSeq > sentRead) {
    return ReceiptPlan(delivered: recvSeq, read: recvSeq);
  }
  if (wantDelivered && recvSeq > sentDelivered) {
    return ReceiptPlan(delivered: recvSeq);
  }
  return null;
}

/// Runs a callback once per key, [delay] after the first request in a burst. Requests that arrive
/// while one is waiting are coalesced into it, so a busy chat cannot postpone its receipt forever.
class Debouncer {
  Debouncer(this.delay);

  final Duration delay;
  final _timers = <String, Timer>{};

  void schedule(String key, void Function() run) {
    if (_timers.containsKey(key)) return;
    _timers[key] = Timer(delay, () {
      _timers.remove(key);
      run();
    });
  }

  bool isPending(String key) => _timers.containsKey(key);

  void cancel() {
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
  }
}

/// How far the other person has got with one of my messages in a 1:1 chat.
enum MessageReceipt { sent, delivered, read }

MessageReceipt receiptOf(Conversation c, ChatMessage m) {
  if (m.seq <= 0 || m.sendStatus != MessageSendStatus.sent) {
    return MessageReceipt.sent;
  }
  final r = c.receipts[c.peer];
  if (r == null) return MessageReceipt.sent;
  if (r.read >= m.seq) return MessageReceipt.read;
  if (r.delivered >= m.seq) return MessageReceipt.delivered;
  return MessageReceipt.sent;
}

/// Where each other member of a group stands with one of my messages.
class GroupReceipts {
  const GroupReceipts({
    required this.read,
    required this.delivered,
    required this.pending,
  });

  /// Members whose read watermark covers the message.
  final List<String> read;

  /// Members who have the message but have not read it yet.
  final List<String> delivered;

  /// Members who do not have it yet.
  final List<String> pending;

  int get total => read.length + delivered.length + pending.length;
}

/// The group's other active members (joined or invited, not the author), each in one list.
GroupReceipts groupReceiptsFor(Conversation c, ChatMessage m) {
  final read = <String>[], delivered = <String>[], pending = <String>[];
  final isConfirmed = m.seq > 0 && m.sendStatus == MessageSendStatus.sent;
  for (final member in c.members) {
    if (!member.active || member.username == m.sender) continue;
    if (!isConfirmed) {
      pending.add(member.username);
      continue;
    }
    final r = c.receipts[member.username];
    if (r != null && r.read >= m.seq) {
      read.add(member.username);
    } else if (r != null && r.delivered >= m.seq) {
      delivered.add(member.username);
    } else {
      pending.add(member.username);
    }
  }
  return GroupReceipts(read: read, delivered: delivered, pending: pending);
}

/// True for my newest ordinary message in [c], the one the group summary hangs under.
bool isLatestOwnMessage(Conversation c, ChatMessage m) {
  final latest = c.latestOwnSeq;
  return latest > 0 && m.mine && m.ctl == null && m.seq == latest;
}
