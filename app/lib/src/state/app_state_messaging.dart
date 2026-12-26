// Link previews, attachments, message sending and content reporting: part of [YapApp]
// (see app_state.dart).

part of 'app_state.dart';

extension YapAppMessaging on YapApp {
  // ---------------------------------------------------------- link previews

  Future<void> setLinkPreviews(bool on) => updateSettings((s) => s.linkPreviews = on);

  /// Submit a voluntary moderation report to the server (`POST /api/v1/reports`).
  /// Returns the created report id.
  Future<String> reportContent({
    required String reason,
    String? targetUsername,
    String? conversationId,
    int? messageSeq,
    String? details,
    String? excerpt,
  }) =>
      api.submitReport(
        reason: reason,
        targetUsername: targetUsername,
        conversationId: conversationId,
        messageSeq: messageSeq,
        details: details,
        excerpt: excerpt,
      );

  /// A card for the first link in [text], or none. Never blocks sending for long and never
  /// fails the send: a message goes out without a card if the page cannot be fetched.
  Future<List<LinkPreview>> _previewsFor(Conversation c, String text) async {
    if (!linkPreviews) return const [];
    final urls = extractUrls(text);
    if (urls.isEmpty) return const [];
    // The composer shows the card as "being built" and can cancel it (the message then goes
    // out without a card).
    final skipped = Completer<void>();
    pendingPreview.value = PendingPreview(
      url: urls.first.toString(),
      skip: () {
        if (!skipped.isCompleted) skipped.complete();
      },
    );
    try {
      final fetched = api.linkPreview(urls.first.toString()).timeout(const Duration(seconds: 5));
      final LinkPreviewDto? p = await Future.any<LinkPreviewDto?>([fetched, skipped.future.then((_) => null)]);
      if (p == null) return const [];
      Attachment? image;
      final bytes = p.imageBytes;
      if (bytes != null && p.imageMime != null) {
        // The picture goes up encrypted like any attachment, so the recipient fetches it from
        // our server and never contacts the linked site.
        final key = randomBytes(32);
        final sealed = await core.blobSealAsync(key, bytes);
        final id = await api.uploadBlob(c.id, sealed);
        final size = await imageSize(bytes);
        image = Attachment(id: id, key: key, name: 'preview', mime: p.imageMime!, size: bytes.length, width: size?.$1, height: size?.$2);
      }
      return [LinkPreview(url: urls.first.toString(), title: p.title, description: p.description, site: p.site, image: image)];
    } catch (_) {
      return const [];
    } finally {
      pendingPreview.value = null;
    }
  }

  /// Send files (with an optional caption and optional reply target) as one message. Each file is
  /// encrypted on this device under its own random key and only the ciphertext is uploaded.
  Future<int?> sendFiles(
    Conversation c,
    List<OutgoingFile> files, {
    String caption = '',
    List<LinkPreview> previews = const [],
    int? replyToSeq,
  }) async {
    if (files.isEmpty) return null;
    if (files.length > maxAttachmentsPerMessage) {
      throw ApiException(0, 'You can send up to $maxAttachmentsPerMessage files at once.');
    }
    if (replyToSeq != null && replyToSeq <= 0) {
      throw ArgumentError.value(replyToSeq, 'replyToSeq', 'must be a positive sequence number');
    }
    for (final f in files) {
      if (f.bytes.length > maxAttachmentBytes) {
        throw ApiException(0, '"${f.name}" is too large (the limit is ${maxAttachmentBytes ~/ (1024 * 1024)} MB).');
      }
    }
    _checkCanSend(c);
    final prepared = await _prepareFiles(files);
    final uploaded = <String>[];
    final atts = <Attachment>[];
    busy.add(c.id);
    _notifyStateChange(mlsChanged: false);
    ChatMessage? sent;
    try {
      for (final f in prepared) {
        final key = randomBytes(32);
        final sealed = await core.blobSealAsync(key, f.bytes);
        final id = await api.uploadBlob(c.id, sealed);
        uploaded.add(id);
        atts.add(Attachment(id: id, key: key, name: f.name, mime: f.mime, size: f.bytes.length, width: f.width, height: f.height));
      }
      sent = await _post(c, caption.trim(), atts, previews, replyToSeq: replyToSeq);
    } catch (_) {
      diagnostics.record('send', 'send.failed', 'Files were not sent');
      // Do not leave orphaned ciphertext on the server.
      for (final id in uploaded) {
        unawaited(api.deleteBlob(id).catchError((Object _) {}));
      }
      rethrow;
    } finally {
      busy.remove(c.id);
      _notifyStateChange(mlsChanged: false);
    }
    return sent.seq;
  }

  /// The files as they will be sent: photos converted or re-encoded where the plan says so, and
  /// metadata removed (see photo_plan.dart and photo_prepare.dart). A photo that cannot be sent
  /// stops the whole message, with a reason.
  Future<List<OutgoingFile>> _prepareFiles(List<OutgoingFile> files) async {
    final out = <OutgoingFile>[];
    for (final f in files) {
      try {
        out.add(
          await preparePhoto(
            f,
            strip: settings.stripPhotoMetadata,
            quality: settings.photoQuality,
            encoder: platformPhotoEncoder,
          ),
        );
      } on PhotoRefused catch (e) {
        diagnostics.record('photo', 'photo.refused', e.encoderMissing ? 'Photo format not convertible here' : 'Photo refused');
        throw ApiException(0, e.reason == PhotoRefuseReason.damaged
            ? MediaStrings.photoDamaged
            : e.encoderMissing
                ? MediaStrings.photoCannotSendHere
                : kIsWeb
                    ? MediaStrings.photoCannotSend
                    : MediaStrings.photoCannotSendHere);
      }
    }
    return out;
  }

  void _checkCanSend(Conversation c) {
    if (c.stale) {
      throw ApiException(0, c.isGroup
          ? GroupStrings.readOnlyGroup
          : 'This chat can no longer receive messages on this device. Start a new chat with ${c.peer}.');
    }
    if (c.state == ConversationState.declined) {
      throw ApiException(403, 'The other person declined this conversation');
    }
  }

  Future<ChatMessage> _post(Conversation c, String body, List<Attachment> atts, List<LinkPreview> previews,
      {int? replyToSeq}) async {
    final sent = await _send(c, body: body, atts: atts, previews: previews, replyToSeq: replyToSeq);
    clearDraft(c);
    return sent;
  }

  /// Encrypt and post one message and do the local bookkeeping. Serialized via `_exclusive` so
  /// MLS encryption can never collide with staged commits or incoming log commits.
  /// [ctl] makes it a control message (see docs/CORE_API.md): `rcpt`, `meta`, `timer` change state
  /// on every device and are not shown; `sys` is a line shown in the chat ("ana added bo").
  Future<ChatMessage> _send(
    Conversation c, {
    String body = '',
    List<Attachment> atts = const [],
    List<LinkPreview> previews = const [],
    String? ctl,
    Map<String, dynamic>? data,
    int? replyToSeq,
    void Function()? onPosted,
  }) => _exclusive(() async {
    _checkCanSend(c);
    if (!c.messagesLoaded) await ensureMessagesLoaded(c.id);
    final now = DateTime.now();
    // Ordinary messages carry the chat's timer (see app_state_expiry.dart); control messages never expire.
    final ex = ctl == null ? _exFor(c) : 0;
    final payload = jsonEncode({
      'v': 2,
      'ts': now.millisecondsSinceEpoch,
      // Control messages keep a (empty) body so older apps do not choke on a missing field.
      'body': body,
      if (atts.isNotEmpty) 'att': [for (final a in atts) a.toJson()],
      if (previews.isNotEmpty) 'pv': [for (final p in previews) p.toJson()],
      if (replyToSeq != null) 'rp': {'s': replyToSeq},
      'ctl': ?ctl,
      'cd': ?data,
      if (ex > 0) 'ex': ex,
    });
    final ct = core.convEncrypt(_device!, uuidBytes(c.id), Uint8List.fromList(utf8.encode(payload)));
    await _saveDevice();
    // Only ordinary messages may notify the other people's devices; control messages never do.
    final seq = await api.postMessage(c.id, 1, ct, notify: ctl == null);
    onPosted?.call();
    final m = ChatMessage(
      seq: seq,
      mine: true,
      time: now,
      text: body,
      attachments: atts,
      previews: previews,
      sender: username ?? '',
      ctl: ctl,
      data: data,
      ex: ex,
      rp: replyToSeq,
    );
    var messagesChanged = false;
    if (ctl == null || m.isSystem) {
      c.addMessage(m);
      messagesChanged = true;
    }
    c.sentSeqs.add(seq);
    // In a direct chat, sending clears the other person's draft; in a group others may still be typing.
    if (ctl == null && !c.isGroup && c.typers.isNotEmpty) {
      c.typers.clear();
      _typingDirtyConvs.add(c.id);
    }
    _advanceOwn(c);
    if (ctl != 'rcpt' && ctl != 'call') _archiveQueue.add((conv: c.id, message: m));
    if (ctl != null) {
      _applyControl(c, m);
      if (_controlMutatesMessages(ctl)) messagesChanged = true;
    }
    if (messagesChanged) await _saveMessages(c);
    await _saveConvs();
    _rt?.sendAck(c.id, c.lastSeq);
    _notifyStateChange(mlsChanged: false, forceCall: ctl == 'call');
    _armExpiry();
    unawaited(_flushArchive());
    if (ctl == null && settings.sounds && foreground && calls.session == null) {
      unawaited(_messageSounds.play(incoming: false));
    }
    return m;
  });

  // ------------------------------------------------------------ attachments

  /// The decrypted bytes of an attachment: downloaded and decrypted on first use, then kept in
  /// memory (up to [_blobCacheLimit]). With [keep] false the bytes are not kept: a large video
  /// is read once and handed on, so the decrypted copy does not stay in memory. Throws
  /// [AttachmentException] (an [ApiException]) with the reason, if it cannot be fetched or does not
  /// match its key (it was tampered with).
  Future<Uint8List> loadAttachment(Attachment a, {bool keep = true}) {
    final hit = _blobCache.remove(a.id);
    if (hit != null) {
      _blobCache[a.id] = hit; // most recently used
      return Future.value(hit);
    }
    return _blobLoading.putIfAbsent(a.id, () async {
      try {
        final Uint8List sealed;
        try {
          sealed = await api.downloadBlob(a.id);
        } on ApiException catch (e) {
          final failure = e.status == 404 ? AttachmentFailure.gone : AttachmentFailure.network;
          throw AttachmentException(failure, e.status, e.message, cause: e.cause);
        }
        final Uint8List plain;
        try {
          plain = await core.blobOpenAsync(a.key, sealed);
        } on CoreException {
          throw AttachmentException(AttachmentFailure.decrypt, 0, 'This file is damaged and cannot be opened');
        }
        if (!keep) return plain;
        _blobCache[a.id] = plain;
        _blobCacheBytes += plain.length;
        while (_blobCacheBytes > YapApp._blobCacheLimit && _blobCache.length > 1) {
          final oldest = _blobCache.keys.first;
          _blobCacheBytes -= _blobCache.remove(oldest)!.length;
        }
        return plain;
      } finally {
        _blobLoading.remove(a.id);
      }
    });
  }
}
