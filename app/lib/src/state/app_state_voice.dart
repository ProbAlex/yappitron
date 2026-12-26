// Voice messages: sending, loading for playback, and which ones this device has played. Part of
// [YapApp] (see app_state.dart). The recorder and player live in lib/src/audio/.

part of 'app_state.dart';

extension YapAppVoice on YapApp {
  /// Send a recording as a voice message. The bytes are sealed and uploaded like any other
  /// attachment, and the message carries the duration and peaks (docs/CORE_API.md). Limits are
  /// checked before anything goes to the server.
  Future<void> sendVoice(Conversation c, VoiceClip clip) async {
    if (clip.durationMs < minVoiceMs) {
      throw ApiException(0, VoiceStrings.tooShort);
    }
    if (clip.durationMs > maxVoiceMs) {
      throw ApiException(0, VoiceStrings.tooLong);
    }
    if (clip.bytes.length > maxVoiceBytes) {
      throw ApiException(0, VoiceStrings.tooBig);
    }
    if (clip.bytes.isEmpty) {
      throw ApiException(0, VoiceStrings.tooShort);
    }
    _checkCanSend(c);
    final mime = voiceMimeFor(clip.mime);
    final bytes = Uint8List.fromList(clip.bytes);
    final key = randomBytes(32);
    busy.add(c.id);
    notifyListeners();
    String? uploaded;
    try {
      final sealed = await core.blobSealAsync(key, bytes);
      final id = await api.uploadBlob(c.id, sealed);
      uploaded = id;
      final att = Attachment(
        id: id,
        key: key,
        name: voiceFileName(mime),
        mime: mime,
        size: bytes.length,
        voice: true,
        durationMs: clip.durationMs,
        peaks: clip.peaks.length == voicePeakCount
            ? List<int>.of(clip.peaks)
            : null,
      );
      await _send(c, atts: [att]);
    } catch (_) {
      // Do not leave orphaned ciphertext on the server.
      if (uploaded != null) {
        unawaited(api.deleteBlob(uploaded).catchError((Object _) {}));
      }
      rethrow;
    } finally {
      busy.remove(c.id);
      notifyListeners();
    }
  }

  /// The decrypted bytes of a voice message, for the player (the same cache as other attachments).
  Future<Uint8List> loadVoice(Attachment a) => loadAttachment(a);

  /// Whether this device has played a voice message (or passed 90 % of it). The sender's own
  /// messages count as played.
  bool isPlayed(String conversationId, int seq) {
    final c = conversation(conversationId);
    if (c == null) return false;
    for (final m in c.messages) {
      if (m.seq == seq) {
        if (m.mine) return true;
        break;
      }
    }
    return c.playedVoice.contains(seq);
  }

  /// Marks a voice message as played on this device. Stored with the conversation's record.
  Future<void> markPlayed(String conversationId, int seq) async {
    final c = conversation(conversationId);
    if (c == null || !c.playedVoice.add(seq)) return;
    c.touch();
    // Without a signed-in session there is no key to seal the record with; the mark is kept in memory.
    if (_localKey != null) await _saveConvs();
    _notifyStateChange(mlsChanged: false);
  }

  /// The first voice message after [afterSeq] that is not played yet, for "play the next one".
  /// Skips this device's own messages, expired ones and anything that is not a voice message.
  ({ChatMessage message, Attachment voice})? nextUnplayedVoice(
    String conversationId,
    int afterSeq,
  ) {
    final c = conversation(conversationId);
    if (c == null) return null;
    final now = DateTime.now();
    for (final m in c.messages) {
      if (m.seq <= afterSeq ||
          m.mine ||
          m.retracted ||
          isHiddenFromBlocked(m) ||
          m.expiredAt(now) ||
          c.playedVoice.contains(m.seq)) {
        continue;
      }
      for (final a in m.attachments) {
        if (a.isVoice) return (message: m, voice: a);
      }
    }
    return null;
  }
}
