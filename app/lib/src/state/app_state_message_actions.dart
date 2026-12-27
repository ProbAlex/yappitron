// What the person does to a message: delete it (and undo a send), react, edit, reply and copy.
// The controls travel as encrypted control messages (docs/CORE_API.md); the handling on
// every device is in message_controls.dart. Part of [YapApp] (see app_state.dart).

part of 'app_state.dart';

/// How long after sending a message can be taken back at once ("undo send").
const undoWindow = Duration(seconds: 5);

enum MessageActionFailure {
  notFound,
  notYours,
  editClosed,
  undoClosed,
  emptyText,
  tooLong,
  badEmoji,
}

/// A message action that is not allowed. [message] is ready to show.
class MessageActionException implements Exception {
  MessageActionException(this.failure, this.message);
  final MessageActionFailure failure;
  final String message;

  @override
  String toString() => 'MessageActionException(${failure.name}): $message';
}

extension YapAppMessageActions on YapApp {
  /// Whether the person may delete [m]: their own ordinary message that is not deleted yet.
  bool canRetract(ChatMessage m) => m.mine && m.ctl == null && !m.retracted;

  /// Whether [m] can still be edited: [canRetract], and within [editWindow] of when it was sent.
  bool canEdit(ChatMessage m, {DateTime? now}) =>
      canRetract(m) && (now ?? DateTime.now()).difference(m.time) <= editWindow;

  /// Whether a send can still be undone: [canRetract], and within [undoWindow].
  bool canUndo(ChatMessage m, {DateTime? now}) =>
      canRetract(m) && (now ?? DateTime.now()).difference(m.time) < undoWindow;

  /// The text to put on the clipboard for [m], or null when there is none (deleted, or only files).
  String? copyableText(ChatMessage m) =>
      m.retracted || m.text.isEmpty ? null : m.text;

  /// Send a text message, optionally as a reply to the message [replyToSeq] of the same chat.
  Future<void> sendMessage(
    Conversation c,
    String text, {
    int? replyToSeq,
  }) async {
    final body = text.trim();
    if (body.isEmpty) return;
    if (replyToSeq != null && replyToSeq <= 0) {
      throw ArgumentError.value(
        replyToSeq,
        'replyToSeq',
        'must be a positive sequence number',
      );
    }
    _checkCanSend(c);
    await _post(
      c,
      body,
      const [],
      await _previewsFor(c, body),
      replyToSeq: replyToSeq,
    );
  }

  /// 0ms optimistic instant text send: validates synchronously, immediately appends a pending
  /// bubble to [c.pendingMessages] and notifies listeners before touching the network, then
  /// delivers in FIFO order per conversation in the background.
  ({ChatMessage pending, Future<ChatMessage?> done}) sendMessageOptimistic(
    Conversation c,
    String text, {
    int? replyToSeq,
  }) {
    final body = text.trim();
    if (body.isEmpty) {
      throw MessageActionException(
        MessageActionFailure.emptyText,
        ChatStrings.emptyEdit,
      );
    }
    if (body.length > maxMessageChars) {
      throw MessageActionException(
        MessageActionFailure.tooLong,
        ChatStrings.tooLong,
      );
    }
    if (replyToSeq != null && replyToSeq <= 0) {
      throw ArgumentError.value(
        replyToSeq,
        'replyToSeq',
        'must be a positive sequence number',
      );
    }
    _checkCanSend(c);
    if (_device == null) {
      throw StateError('Device is not initialized');
    }
    final id = ++_localMsgSeq;
    final pending = ChatMessage(
      seq: -id,
      localId: 'loc-$id',
      mine: true,
      time: DateTime.now(),
      text: body,
      sender: username ?? '',
      rp: replyToSeq,
      sendStatus: MessageSendStatus.sending,
    );
    c.pendingMessages.add(pending);
    c.touch();
    clearDraft(c);
    _notifyStateChange(mlsChanged: false);
    final done = _enqueueOutbox(c.id, () => _dispatchOptimistic(c, pending));
    return (pending: pending, done: done);
  }

  Future<ChatMessage?> _enqueueOutbox(
    String convId,
    Future<ChatMessage?> Function() job,
  ) {
    final prev = _outboxQueues[convId] ?? Future<void>.value();
    final completer = Completer<ChatMessage?>();
    final next = prev.catchError((Object _) {}).then((_) async {
      try {
        completer.complete(await job());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _outboxQueues[convId] = next;
    unawaited(
      next.whenComplete(() {
        if (identical(_outboxQueues[convId], next)) {
          _outboxQueues.remove(convId);
        }
      }),
    );
    return completer.future;
  }

  Future<ChatMessage?> _dispatchOptimistic(
    Conversation c,
    ChatMessage pending,
  ) async {
    if (_disposed || pending.cancelRequested || !c.pendingMessages.contains(pending)) {
      if (c.pendingMessages.remove(pending)) {
        c.touch();
        _notifyStateChange(mlsChanged: false);
      }
      return null;
    }
    try {
      final previews = await _previewsFor(
        c,
        pending.text,
        timeout: const Duration(milliseconds: 2500),
        showPending: false,
      );
      if (_disposed || pending.cancelRequested || !c.pendingMessages.contains(pending)) {
        if (c.pendingMessages.remove(pending)) {
          c.touch();
          _notifyStateChange(mlsChanged: false);
        }
        return null;
      }
      final sent = await _send(
        c,
        body: pending.text,
        previews: previews,
        replyToSeq: pending.rp,
        localId: pending.localId,
        pendingToReplace: pending,
        deferPersistence: true,
      );
      if (pending.cancelRequested && !_disposed) {
        try {
          await retractMessage(c.id, sent.seq);
        } on ApiException {
          // Best-effort auto-retract if the user cancelled while the POST was in flight.
        } on MessageActionException {
          // Already retracted or removed.
        }
      }
      return sent;
    } on ApiException catch (e) {
      if (!_disposed && c.pendingMessages.contains(pending)) {
        pending
          ..sendStatus = MessageSendStatus.failed
          ..sendError = e.message;
        c.touch();
        _notifyStateChange(mlsChanged: false);
      }
      return null;
    } catch (e) {
      if (!_disposed && c.pendingMessages.contains(pending)) {
        pending
          ..sendStatus = MessageSendStatus.failed
          ..sendError = '$e';
        c.touch();
        _notifyStateChange(mlsChanged: false);
      }
      return null;
    }
  }

  /// Retry a failed optimistic message by [localId].
  Future<void> retryPendingMessage(String convId, String localId) async {
    final c = _convs[convId];
    if (c == null) return;
    final idx = c.pendingMessages.indexWhere((m) => m.localId == localId);
    if (idx < 0) return;
    final pending = c.pendingMessages[idx];
    if (pending.sendStatus != MessageSendStatus.failed) return;
    pending
      ..sendStatus = MessageSendStatus.sending
      ..sendError = null
      ..cancelRequested = false;
    c.touch();
    _notifyStateChange(mlsChanged: false);
    await _enqueueOutbox(c.id, () => _dispatchOptimistic(c, pending));
  }

  /// Discard an optimistic pending or failed message locally.
  void discardPendingMessage(String convId, String localId) {
    final c = _convs[convId];
    if (c == null) return;
    final idx = c.pendingMessages.indexWhere((m) => m.localId == localId);
    if (idx < 0) return;
    final pending = c.pendingMessages.removeAt(idx);
    pending.cancelRequested = true;
    c.touch();
    _notifyStateChange(mlsChanged: false);
  }

  /// Cancel an optimistic send (if still queued or in flight) or undo/retract it if it has already
  /// been confirmed by the server.
  Future<void> cancelPendingOrUndo(
    String convId, {
    String? localId,
    int? seq,
  }) async {
    final c = _convs[convId];
    if (c == null) return;
    if (localId != null) {
      final idx = c.pendingMessages.indexWhere((m) => m.localId == localId);
      if (idx >= 0) {
        final pending = c.pendingMessages.removeAt(idx);
        pending.cancelRequested = true;
        c.touch();
        _notifyStateChange(mlsChanged: false);
        return;
      }
      // Already graduated to confirmed messages: undo by its confirmed sequence number.
      for (var i = c.messages.length - 1; i >= 0; i--) {
        final m = c.messages[i];
        if (m.localId == localId) {
          await undoSend(convId, m.seq);
          return;
        }
      }
    }
    if (seq != null) {
      await undoSend(convId, seq);
    }
  }

  /// Delete one of my messages for everyone in the chat. Its text, files and previews are removed
  /// here and on every other device; the files are also deleted on the server, and the message's
  /// archive copy is removed. Deleting a message that is already deleted does nothing.
  Future<void> retractMessage(String conversationId, int seq) async {
    final c = _conversationFor(conversationId);
    final m = _messageFor(c, seq);
    if (!m.mine) {
      throw MessageActionException(
        MessageActionFailure.notYours,
        ChatStrings.notYours,
      );
    }
    if (m.retracted) return;
    // Read before sending: the control removes these from the message.
    final files = [
      for (final a in m.attachments) a.id,
      for (final p in m.previews)
        if (p.image != null) p.image!.id,
    ];
    await _send(c, ctl: 'retract', data: {'t': seq});
    // Best effort: a file that stays on the server is still encrypted, and the log is pruned later.
    for (final id in files) {
      unawaited(api.deleteBlob(id).catchError((Object _) {}));
    }
    _archiveQueue.removeWhere((e) => e.conv == c.id && e.message.seq == seq);
    unawaited(api.deleteArchive(c.id, [seq]).catchError((Object _) {}));
  }

  /// Take back a message sent within [undoWindow]. Otherwise the same as [retractMessage].
  Future<void> undoSend(String conversationId, int seq) async {
    final m = _messageFor(_conversationFor(conversationId), seq);
    if (!canUndo(m)) {
      throw MessageActionException(
        MessageActionFailure.undoClosed,
        ChatStrings.undoClosed,
      );
    }
    await retractMessage(conversationId, seq);
  }

  /// Set my reaction on a message to [emoji]; null removes it. One reaction per person.
  Future<void> setReaction(
    String conversationId,
    int seq,
    String? emoji,
  ) async {
    final c = _conversationFor(conversationId);
    final m = _messageFor(c, seq);
    if (m.retracted) {
      throw MessageActionException(
        MessageActionFailure.notFound,
        ChatStrings.notFound,
      );
    }
    if (emoji == null) {
      // The removal names the emoji it removes; with none of mine on the message there is nothing to do.
      final current = username == null ? null : m.reactions[username];
      if (current == null) return;
      await _send(c, ctl: 'react', data: {'t': seq, 'e': current, 'on': false});
      return;
    }
    if (!isReactionEmoji(emoji)) {
      throw MessageActionException(
        MessageActionFailure.badEmoji,
        ChatStrings.pickOneEmoji,
      );
    }
    await _send(c, ctl: 'react', data: {'t': seq, 'e': emoji, 'on': true});
  }

  /// Pin or unpin an ordinary message in a chat. Any joined member may pin any message. The
  /// control is encrypted like any other and every device keeps the newest pin per message.
  Future<void> setMessagePinned(String conversationId, int seq, bool on) async {
    final c = _conversationFor(conversationId);
    final m = _messageFor(c, seq);
    if (m.retracted) {
      throw MessageActionException(
        MessageActionFailure.notFound,
        ChatStrings.notFound,
      );
    }
    await _send(c, ctl: 'pin', data: {'t': seq, 'on': on});
  }

  /// The pinned messages of [conversationId] that are still here, newest first.
  List<ChatMessage> pinnedMessages(String conversationId) {
    final c = _convs[conversationId];
    if (c == null) return const [];
    return [
      for (final m in c.pinnedMessages)
        if (!isHiddenFromBlocked(m)) m,
    ];
  }

  /// Replace the text of one of my messages. Only within [editWindow] of sending it. The text is
  /// trimmed; a message with files may have its text removed.
  Future<void> editMessage(
    String conversationId,
    int seq,
    String newText,
  ) async {
    final c = _conversationFor(conversationId);
    final m = _messageFor(c, seq);
    if (!m.mine) {
      throw MessageActionException(
        MessageActionFailure.notYours,
        ChatStrings.notYours,
      );
    }
    if (m.retracted) {
      throw MessageActionException(
        MessageActionFailure.notFound,
        ChatStrings.notFound,
      );
    }
    if (!canEdit(m)) {
      throw MessageActionException(
        MessageActionFailure.editClosed,
        ChatStrings.editClosed,
      );
    }
    final text = newText.trim();
    if (text.isEmpty && m.attachments.isEmpty) {
      throw MessageActionException(
        MessageActionFailure.emptyText,
        ChatStrings.emptyEdit,
      );
    }
    if (text.length > maxMessageChars) {
      throw MessageActionException(
        MessageActionFailure.tooLong,
        ChatStrings.tooLong,
      );
    }
    await _send(c, ctl: 'edit', data: {'t': seq, 'b': text});
  }

  Conversation _conversationFor(String id) =>
      _convs[id] ??
      (throw MessageActionException(
        MessageActionFailure.notFound,
        ChatStrings.notFound,
      ));

  /// The ordinary message [seq] in [c], or a [MessageActionException] when it is not there.
  ChatMessage _messageFor(Conversation c, int seq) {
    final m = c.messageAt(seq);
    if (m == null || m.ctl != null) {
      throw MessageActionException(
        MessageActionFailure.notFound,
        ChatStrings.notFound,
      );
    }
    return m;
  }
}
