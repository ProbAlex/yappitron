// The composer: a pill field on a frosted footer, with "+" for photos, video and files, a reply or
// edit bar above it, chosen files staged in a tray above the field, and the send button that glows
// when there is something to send. Sending runs here: replies carry the message they answer, edits
// go to the 15 minute window, and a sent message can be taken back for a few seconds (the Sent /
// Undo pill is the screen's).

import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../attachments.dart';
import '../home_screen.dart' show isTouchPlatform;
import '../strings/chat.dart';
import '../strings/media.dart';
import '../theme/glow_send_button.dart';
import '../theme/theme.dart';
import 'chat_timeline.dart';
import 'paste_images.dart';
import 'paste_naming.dart';
import 'voice_composer.dart';

/// The mic slot on the right of an empty field, filled by the voice composer.
typedef MicSlotBuilder = Widget Function(BuildContext context);

/// Chooses files of [kind]. Called straight from the tap in the browser so the dialog opens.
typedef PickFiles = Future<List<OutgoingFile>> Function(AttachKind kind);

class ChatComposer extends StatefulWidget {
  const ChatComposer({
    super.key,
    required this.app,
    required this.conversation,
    required this.controller,
    required this.focus,
    required this.enabled,
    required this.hint,
    required this.replyTo,
    required this.editing,
    required this.onCancelReply,
    required this.onCancelEdit,
    required this.onChanged,
    required this.onFailed,
    required this.onSentUndoable,
    this.onSentPending,
    this.micSlotBuilder,
    this.pickFiles = pickOutgoingFiles,
  });

  final YapApp app;
  final Conversation conversation;
  final TextEditingController controller;
  final FocusNode focus;
  final bool enabled;
  final String hint;

  /// The message a new message will answer, or null.
  final ChatMessage? replyTo;

  /// The message being edited, or null. While set, the text is the new text of that message.
  final ChatMessage? editing;
  final VoidCallback onCancelReply;
  final VoidCallback onCancelEdit;

  /// The draft changed (typing preview). Not called while editing.
  final ValueChanged<String> onChanged;

  /// A text message could not be sent: [text] and [replyToSeq] are kept for a retry.
  final void Function(String text, int? replyToSeq) onFailed;

  /// A text message was sent and can be taken back: its sequence number.
  final ValueChanged<int> onSentUndoable;

  /// When set, plain text sends use the 0ms optimistic outbox and notify with the pending
  /// message's `localId` immediately (so the host can render pending bubbles and arm Undo).
  final ValueChanged<String>? onSentPending;
  final MicSlotBuilder? micSlotBuilder;

  /// How files are chosen for the attach menu. Tests replace it with a stub.
  final PickFiles pickFiles;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  /// Files chosen and waiting on the message bar, sent with the next Send.
  List<OutgoingFile> _staged = const [];
  bool _sending = false;
  String? _error;
  bool _attaching = false;
  late final VoidCallback _stopPasteListener;
  late final ValueNotifier<bool> _hasContent = ValueNotifier<bool>(
    _computeHasContent(),
  );

  YapApp get app => widget.app;

  bool _computeHasContent() =>
      widget.controller.text.trim().isNotEmpty ||
      widget.editing != null ||
      _staged.isNotEmpty;

  void _syncHasContent() {
    final next = _computeHasContent();
    if (_hasContent.value != next) {
      _hasContent.value = next;
    }
  }

  /// The newest message of mine with this text: the one that was just sent.
  ChatMessage? _latestOwn(String text) {
    for (final m in widget.conversation.messages.reversed) {
      if (m.mine && m.ctl == null && m.text == text) return m;
    }
    return null;
  }

  ChatMessage? _ownSeq(int seq) {
    for (final m in widget.conversation.messages.reversed) {
      if (m.seq == seq) return m;
    }
    return null;
  }

  static final _safeImageFilename = RegExp(
    r'^[A-Za-z0-9._-]+\.(?:gif|png|jpe?g|webp)$',
    caseSensitive: false,
  );

  static String _sanitizeKeyboardUriName(String uri) {
    if (uri.isEmpty) return '';
    final parsed = Uri.tryParse(uri);
    final segment = parsed != null && parsed.pathSegments.isNotEmpty
        ? parsed.pathSegments.last
        : uri.split('/').last.split('\\').last;
    final clean = segment.trim();
    if (clean.isEmpty || clean.contains('..') || clean.length > 120) return '';
    return _safeImageFilename.hasMatch(clean) ? clean : '';
  }

  Future<void> _onKeyboardContentInserted(
    KeyboardInsertedContent content,
  ) async {
    if (!mounted ||
        !widget.enabled ||
        widget.editing != null ||
        _attaching ||
        _sending) {
      return;
    }
    final bytes = content.data;
    if (bytes == null || bytes.isEmpty) {
      setState(() => _error = ChatStrings.couldNotAttach);
      return;
    }
    if (bytes.length > maxAttachmentBytes) {
      setState(() => _error = ChatStrings.fileTooLarge);
      return;
    }
    final cleanName = _sanitizeKeyboardUriName(content.uri);
    final info = pastedFileInfo(
      rawType: content.mimeType,
      rawName: cleanName,
      bytes: bytes,
    );
    try {
      final file = await prepareOutgoingFile(info.name, bytes, mime: info.mime);
      if (!mounted ||
          !widget.enabled ||
          widget.editing != null ||
          _sending) {
        return;
      }
      _stageFiles([file]);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = ChatStrings.couldNotAttach);
    }
  }

  Future<void> _send() async {
    if (_sending) return;
    final c = widget.conversation;
    final text = widget.controller.text;
    final body = text.trim();
    final editing = widget.editing;
    final staged = List<OutgoingFile>.of(_staged);
    // Take focus inside the tap before anything clears or rebuilds, so the keyboard stays up.
    if (!widget.focus.hasFocus) widget.focus.requestFocus();
    if (editing != null) {
      setState(() {
        _sending = true;
        _error = null;
      });
      try {
        await app.editMessage(c.id, editing.seq, text);
        if (!mounted) return;
        final current = widget.controller.text;
        final changedDuringEdit = current != text;
        final remaining = changedDuringEdit ? (_draftAfterSent(current, text) ?? current) : null;
        widget.onCancelEdit();
        if (changedDuringEdit) {
          // Keep what was typed during the edit even if exiting edit mode restored an older draft.
          _setDraft(remaining!);
        } else if (widget.controller.text == text) {
          widget.controller.clear();
        }
      } on MessageActionException catch (e) {
        if (mounted) setState(() => _error = e.message);
      } catch (_) {
        if (mounted) setState(() => _error = ChatStrings.couldNotSend);
      } finally {
        if (mounted) {
          setState(() => _sending = false);
          if (!widget.focus.hasFocus) widget.focus.requestFocus();
        }
      }
      return;
    }
    if (body.isEmpty && staged.isEmpty) return;
    final reply = widget.replyTo;
    if (staged.isEmpty && widget.onSentPending != null) {
      try {
        final result = app.sendMessageOptimistic(
          c,
          body,
          replyToSeq: reply?.seq,
        );
        _consumeSentText(text);
        if (reply != null) widget.onCancelReply();
        if (_error != null) setState(() => _error = null);
        final localId = result.pending.localId;
        if (localId != null) widget.onSentPending!(localId);
        unawaited(
          result.done.then(
            (sent) {
              if (mounted && sent != null && app.canUndo(sent)) {
                widget.onSentUndoable(sent.seq);
              }
            },
            onError: (Object _) {},
          ),
        );
      } on MessageActionException catch (e) {
        if (mounted) setState(() => _error = e.message);
      } on ApiException catch (e) {
        if (mounted) setState(() => _error = e.message);
      } catch (_) {
        if (mounted) setState(() => _error = ChatStrings.couldNotSend);
      }
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      if (staged.isEmpty) {
        await app.sendMessage(c, body, replyToSeq: reply?.seq);
        if (!mounted) return;
        // Keep anything typed while the send was in flight; take out only the sent text.
        _consumeSentText(text);
        if (reply != null) widget.onCancelReply();
        final sent = _latestOwn(body);
        if (sent != null && app.canUndo(sent)) widget.onSentUndoable(sent.seq);
      } else {
        final seq = await app.sendFiles(
          c,
          staged,
          caption: text,
          replyToSeq: reply?.seq,
        );
        if (!mounted) return;
        _consumeSentText(text);
        setState(() {
          // Clear only what was sent; anything staged meanwhile stays.
          _staged = [
            for (final f in _staged)
              if (!staged.any((s) => identical(s, f))) f,
          ];
        });
        _syncHasContent();
        if (reply != null) widget.onCancelReply();
        final sent = seq == null ? null : _ownSeq(seq);
        if (sent != null && app.canUndo(sent)) widget.onSentUndoable(sent.seq);
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = staged.isEmpty ? ChatStrings.couldNotSend : ChatStrings.couldNotSendFile);
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
        if (!widget.focus.hasFocus) widget.focus.requestFocus();
      }
    }
  }

  /// The draft left after taking the sent [sent] text out of [current], or null when the person
  /// changed the text so it no longer starts with what was sent.
  String? _draftAfterSent(String current, String sent) {
    if (current == sent) return '';
    if (!current.startsWith(sent)) return null;
    return current.substring(sent.length);
  }

  void _setDraft(String text) {
    widget.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// Remove the sent text from the draft, keeping anything typed around it while in flight.
  void _consumeSentText(String sent) {
    final remaining = _draftAfterSent(widget.controller.text, sent);
    if (remaining == null) return;
    if (remaining.isEmpty) {
      widget.controller.clear();
    } else {
      _setDraft(remaining);
    }
  }

  /// Opens the file dialog straight from the tap (the browser allows it only then), then stages
  /// what was chosen on the message bar.
  Future<void> _attach(AttachKind kind) async {
    if (_attaching || _sending || widget.editing != null) return;
    _attaching = true;
    try {
      final files = await widget.pickFiles(kind);
      if (!mounted || widget.editing != null) return;
      _stageFiles(files);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = ChatStrings.couldNotAttach);
    } finally {
      _attaching = false;
    }
  }

  void _stageFiles(List<OutgoingFile> files) {
    if (!mounted || files.isEmpty || _sending || widget.editing != null) return;
    if (_staged.length + files.length > maxAttachmentsPerMessage) {
      setState(() => _error = ChatStrings.tooManyAttachments);
      return;
    }
    for (final f in files) {
      if (f.bytes.length > maxAttachmentBytes) {
        setState(() => _error = ChatStrings.fileTooLarge);
        return;
      }
    }
    setState(() {
      _staged = [..._staged, ...files];
      _error = null;
    });
    _syncHasContent();
  }

  void _removeStaged(OutgoingFile file) {
    if (_sending) return;
    setState(() => _staged = [for (final f in _staged) if (!identical(f, file)) f]);
    _syncHasContent();
  }

  Future<void> _receivePasted(Future<List<OutgoingFile>> pending) async {
    try {
      final files = await pending;
      if (mounted) _stageFiles(files);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = ChatStrings.couldNotAttach);
    }
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncHasContent);
    // Enter is read before the text field sees it (a hardware handler runs ahead of focus handling,
    // which on the web does not reliably see Enter in a multi-line field).
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    _stopPasteListener = listenForImagePaste(
      () =>
          mounted &&
          widget.enabled &&
          widget.editing == null &&
          !_attaching &&
          !_sending &&
          (ModalRoute.of(context)?.isCurrent ?? true),
      (pending) {
        _receivePasted(pending);
      },
    );
  }

  @override
  void didUpdateWidget(ChatComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncHasContent);
      widget.controller.addListener(_syncHasContent);
    }
    _syncHasContent();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncHasContent);
    _hasContent.dispose();
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _stopPasteListener();
    super.dispose();
  }

  /// Enter sends and Shift+Enter adds a line, when the setting says so and on a keyboard. On phones
  /// Enter is a newline and the send button sends.
  bool _onHardwareKey(KeyEvent event) {
    if (!mounted || !widget.focus.hasFocus) return false;
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.enter) {
      return false;
    }
    final composing = widget.controller.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return false;
    }
    if (isTouchPlatform ||
        !app.settings.enterToSend ||
        HardwareKeyboard.instance.isShiftPressed) {
      return false;
    }
    if (widget.enabled) _send();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final enabled = widget.enabled;
    final theme = Theme.of(context);
    return TextFieldTapRegion(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface,
          border: Border(top: BorderSide(color: c.divider)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              YapSpace.md,
              YapSpace.xs,
              YapSpace.md,
              YapSpace.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.editing != null)
                  _Bar(
                    key: const ValueKey('editing-bar'),
                    icon: Icons.edit_outlined,
                    label: ChatStrings.editingMessage,
                    line: quoteLine(widget.editing!),
                    closeTooltip: ChatStrings.cancelEdit,
                    onClose: () {
                      widget.onCancelEdit();
                    },
                  ),
                if (widget.replyTo != null)
                  _Bar(
                    key: const ValueKey('reply-bar'),
                    icon: Icons.reply_rounded,
                    label: widget.replyTo!.mine
                        ? ChatStrings.replyingToYou
                        : ChatStrings.replyingTo(widget.replyTo!.sender),
                    line: quoteLine(widget.replyTo!),
                    closeTooltip: ChatStrings.cancelReply,
                    onClose: widget.onCancelReply,
                  ),
                if (_staged.isNotEmpty)
                  _StagedTray(
                    key: const ValueKey('staged-tray'),
                    files: _staged,
                    sending: _sending,
                    onRemove: _removeStaged,
                  ),
                VoiceComposer(
                  key: const ValueKey('voice-composer'),
                  enabled: enabled,
                  onSend: (clip) async {
                    await app.sendVoice(widget.conversation, clip);
                    final messages = widget.conversation.messages;
                    if (mounted && messages.isNotEmpty && app.canUndo(messages.last)) widget.onSentUndoable(messages.last.seq);
                  },
                  builder: (context, microphone) => Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      _PlusButton(
                        enabled: enabled && !_sending && widget.editing == null,
                        showPaste: clipboardReadSupported && widget.editing == null,
                        onSelected: _attach,
                      ),
                      const SizedBox(width: YapSpace.xs),
                      Expanded(
                        child: _Field(
                          controller: widget.controller,
                          focus: widget.focus,
                          enabled: enabled,
                          hint: widget.hint,
                          allowMediaInsertion: widget.editing == null,
                          onContentInserted: _onKeyboardContentInserted,
                          onChanged: (v) {
                            if (widget.editing == null) widget.onChanged(v);
                          },
                        ),
                      ),
                      const SizedBox(width: YapSpace.xs),
                      SizedBox(
                        width: YapSpace.tapTarget,
                        height: YapSpace.tapTarget,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _hasContent,
                          builder: (context, hasContent, _) {
                            if (!hasContent) {
                              // Reserved for the mic, so the row does not jump when the first letter lands.
                              return Center(child: widget.micSlotBuilder?.call(context) ?? microphone);
                            }
                            return GlowSendButton(
                              icon: Icons.arrow_upward,
                              active: enabled && !_sending,
                              tooltip: ChatStrings.sendTooltip,
                              onPressed: enabled && !_sending ? _send : null,
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(
                      top: YapSpace.xs,
                      left: YapSpace.xs,
                      right: YapSpace.xs,
                    ),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: theme.textTheme.bodySmall?.copyWith(color: c.danger),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The chosen files waiting above the input, in a bounded wrap of preview chips.
class _StagedTray extends StatelessWidget {
  const _StagedTray({
    super.key,
    required this.files,
    required this.sending,
    required this.onRemove,
  });

  final List<OutgoingFile> files;
  final bool sending;
  final ValueChanged<OutgoingFile> onRemove;

  @override
  Widget build(BuildContext context) {
    final maxHeight = math
        .min(
          240.0,
          (MediaQuery.sizeOf(context).height -
                  MediaQuery.viewInsetsOf(context).bottom) *
              0.25,
        )
        .clamp(76.0, 240.0)
        .toDouble();
    return Padding(
      padding: const EdgeInsets.only(bottom: YapSpace.sm),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final chipWidth = width >= 3 * 220 + 2 * YapSpace.sm
                  ? 220.0
                  : ((width - YapSpace.sm) / 2).clamp(150.0, 220.0);
              return Wrap(
                spacing: YapSpace.sm,
                runSpacing: YapSpace.sm,
                children: [
                  for (final file in files)
                    AttachmentChip(
                      key: ObjectKey(file),
                      file: file,
                      width: chipWidth,
                      uploading: sending,
                      removeEnabled: !sending,
                      onRemove: () => onRemove(file),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.focus,
    required this.enabled,
    required this.hint,
    required this.allowMediaInsertion,
    required this.onChanged,
    required this.onContentInserted,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final bool enabled;
  final String hint;
  final bool allowMediaInsertion;
  final ValueChanged<String> onChanged;
  final ValueChanged<KeyboardInsertedContent> onContentInserted;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final text = Theme.of(context).textTheme;
    final radius = BorderRadius.circular(22);
    final quiet = BorderSide(color: c.divider, width: 1);
    return Semantics(
      label: hint,
      child: TextField(
        controller: controller,
        focusNode: focus,
        enabled: enabled,
        minLines: 1,
        maxLines: 6,
        keyboardType: TextInputType.multiline,
        textCapitalization: TextCapitalization.sentences,
        style: text.bodyLarge,
        onChanged: onChanged,
        onTapOutside: (_) {},
        contentInsertionConfiguration: allowMediaInsertion
            ? ContentInsertionConfiguration(
                allowedMimeTypes: const <String>[
                  'image/gif',
                  'image/png',
                  'image/jpeg',
                  'image/webp',
                  'image/*',
                ],
                onContentInserted: onContentInserted,
              )
            : null,
        decoration: InputDecoration(
          filled: true,
          fillColor: c.surfaceRaised,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 11,
          ),
          hint: ExcludeSemantics(
            child: Text(
              hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodyLarge?.copyWith(color: c.textMuted),
            ),
          ),
          border: OutlineInputBorder(borderRadius: radius, borderSide: quiet),
          enabledBorder: OutlineInputBorder(
            borderRadius: radius,
            borderSide: quiet,
          ),
          disabledBorder: OutlineInputBorder(
            borderRadius: radius,
            borderSide: quiet,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: radius,
            borderSide: BorderSide(color: c.accent, width: 1.5),
          ),
        ),
      ),
    );
  }
}

class _PlusButton extends StatelessWidget {
  const _PlusButton({
    required this.enabled,
    required this.showPaste,
    required this.onSelected,
  });
  final bool enabled;
  final bool showPaste;
  final ValueChanged<AttachKind> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return PopupMenuButton<AttachKind>(
      tooltip: ChatStrings.attachTooltip,
      enabled: enabled,
      borderRadius: BorderRadius.circular(YapRadius.pill),
      onSelected: onSelected,
      itemBuilder: (context) => [
        const PopupMenuItem(
          value: AttachKind.photo,
          child: Text(MediaStrings.attachPhotoOrVideo),
        ),
        const PopupMenuItem(
          value: AttachKind.gif,
          child: Text(MediaStrings.attachGif),
        ),
        if (isTouchPlatform || (kIsWeb && ScreenClass.of(context) != ScreenClass.expanded))
          const PopupMenuItem(
            value: AttachKind.camera,
            child: Text(MediaStrings.attachCamera),
          ),
        const PopupMenuItem(
          value: AttachKind.file,
          child: Text(MediaStrings.attachFile),
        ),
        if (showPaste)
          const PopupMenuItem(
            value: AttachKind.paste,
            child: Text(MediaStrings.attachPasteFromClipboard),
          ),
      ],
      child: SizedBox(
        width: YapSpace.tapTarget,
        height: YapSpace.tapTarget,
        child: Center(
          child: Container(
            width: YapSpace.tapTarget - 8,
            height: YapSpace.tapTarget - 8,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: c.surfaceRaised,
            ),
            child: Icon(
              Icons.add_rounded,
              size: 22,
              color: enabled ? c.accent : c.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({
    super.key,
    required this.icon,
    required this.label,
    required this.line,
    required this.closeTooltip,
    required this.onClose,
  });
  final IconData icon;
  final String label;
  final String line;
  final String closeTooltip;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: YapSpace.xs),
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          YapSpace.sm,
          YapSpace.xs,
          0,
          YapSpace.xs,
        ),
        decoration: BoxDecoration(
          color: c.surfaceRaised,
          borderRadius: BorderRadius.circular(YapRadius.md),
          border: Border.all(color: c.divider, width: 0.75),
        ),
        child: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: c.accentSoft,
                borderRadius: BorderRadius.circular(8),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 15, color: c.accent),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: c.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    line,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: c.text),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: closeTooltip,
              icon: const Icon(Icons.close, size: 18),
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}

/// "Sent. Undo" for a few seconds after a message goes out. Shown above the composer.
class UndoPill extends StatelessWidget {
  const UndoPill({super.key, required this.onUndo});
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Padding(
      padding: const EdgeInsets.only(bottom: YapSpace.xs),
      child: Align(
        alignment: Alignment.center,
        child: Container(
          padding: const EdgeInsets.only(
            left: YapSpace.md,
            right: YapSpace.xxs,
          ),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(YapRadius.pill),
            boxShadow: YapElevation.layered(c.brightness),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                ChatStrings.sentToast,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              TextButton(
                onPressed: onUndo,
                child: Text(
                  ChatStrings.undo,
                  style: TextStyle(
                    color: c.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
