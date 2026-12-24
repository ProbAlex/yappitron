// The composer: a pill field on a frosted footer, with "+" for photos, video and files, a reply or
// edit bar above it, files on their way, and the send button that glows when there is something to
// send. Sending runs here: replies carry the message they answer, edits go to the 15 minute window,
// and a sent message can be taken back for a few seconds (the Sent / Undo pill is the screen's).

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
import '../theme/glass_bar.dart';
import '../theme/glow_send_button.dart';
import '../theme/theme.dart';
import 'chat_timeline.dart';
import 'voice_composer.dart';
import 'paste_images.dart';

/// The mic slot on the right of an empty field, filled by the voice composer.
typedef MicSlotBuilder = Widget Function(BuildContext context);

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
    this.micSlotBuilder,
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
  final MicSlotBuilder? micSlotBuilder;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  /// Files on their way out, by name, while a send is in progress.
  List<String> _sending = const [];
  String? _error;
  bool _attaching = false;
  late final VoidCallback _stopPasteListener;

  YapApp get app => widget.app;

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
      );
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

  Future<void> _send() async {
    final c = widget.conversation;
    final text = widget.controller.text;
    final body = text.trim();
    final editing = widget.editing;
    if (editing != null) {
      try {
        await app.editMessage(c.id, editing.seq, text);
        if (!mounted) return;
        widget.controller.clear();
        widget.onCancelEdit();
      } on MessageActionException catch (e) {
        _toast(e.message);
      }
      return;
    }
    if (body.isEmpty) return;
    final reply = widget.replyTo;
    widget.controller.clear();
    setState(() => _error = null);
    try {
      await app.sendMessage(c, body, replyToSeq: reply?.seq);
      if (!mounted) return;
      if (reply != null) widget.onCancelReply();
      final sent = _latestOwn(body);
      if (sent != null && app.canUndo(sent)) widget.onSentUndoable(sent.seq);
    } catch (_) {
      if (!mounted) return;
      widget.onFailed(body, reply?.seq);
    }
    if (mounted) widget.focus.requestFocus();
  }

  /// Opens the file dialog straight from the tap (the browser allows it only then), then asks for a
  /// caption as before and sends.
  Future<void> _attach(AttachKind kind) async {
    if (!_attaching) await _attachFiles(pickOutgoingFiles(kind));
  }

  Future<void> _attachFiles(Future<List<OutgoingFile>> pending) async {
    if (_attaching) return;
    _attaching = true;
    final c = widget.conversation;
    try {
      final files = await pending;
      if (files.isEmpty || !mounted) return;
      final caption = await confirmSend(
        context,
        files,
        c.peer,
        widget.controller.text,
      );
      if (caption == null || !mounted) return;
      if (caption.trim() == widget.controller.text.trim()) {
        widget.controller.clear();
      }
      setState(() {
        _sending = [for (final f in files) f.name];
        _error = null;
      });
      final seq = await app.sendFiles(c, files, caption: caption);
      if (!mounted) return;
      final sent = seq == null ? null : _ownSeq(seq);
      if (sent != null && app.canUndo(sent)) widget.onSentUndoable(sent.seq);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = ChatStrings.couldNotSendFile);
    } finally {
      _attaching = false;
      if (mounted) setState(() => _sending = const []);
    }
  }

  @override
  void initState() {
    super.initState();
    // Enter is read before the text field sees it (a hardware handler runs ahead of focus handling,
    // which on the web does not reliably see Enter in a multi-line field).
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    _stopPasteListener = listenForImagePaste(
      () => mounted && widget.enabled && widget.editing == null && !_attaching && widget.focus.hasFocus && (ModalRoute.of(context)?.isCurrent ?? true),
      _attachFiles,
    );
  }

  @override
  void dispose() {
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
    return GlassBar(
      bottomHairline: false,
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
                  label: ChatStrings.editingMessage,
                  line: quoteLine(widget.editing!),
                  closeTooltip: ChatStrings.cancelEdit,
                  onClose: () {
                    widget.onCancelEdit();
                  },
                ),
              if (widget.replyTo != null)
                _Bar(
                  label: widget.replyTo!.mine
                      ? ChatStrings.replyingToYou
                      : ChatStrings.replyingTo(widget.replyTo!.sender),
                  line: quoteLine(widget.replyTo!),
                  closeTooltip: ChatStrings.cancelReply,
                  onClose: widget.onCancelReply,
                ),
              if (_sending.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: YapSpace.xs),
                  child: Wrap(
                    spacing: YapSpace.xs,
                    runSpacing: YapSpace.xs,
                    children: [
                      for (final name in _sending) _FileChip(name: name),
                    ],
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(
                    bottom: YapSpace.xs,
                    left: YapSpace.xs,
                  ),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(_error!, style: TextStyle(color: c.danger)),
                  ),
                ),
              VoiceComposer(
                enabled: enabled,
                onSend: (clip) async {
                  await app.sendVoice(widget.conversation, clip);
                  final messages = widget.conversation.messages;
                  if (mounted && messages.isNotEmpty && app.canUndo(messages.last)) widget.onSentUndoable(messages.last.seq);
                },
                builder: (context, microphone) => Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  _PlusButton(enabled: enabled, onSelected: _attach),
                  const SizedBox(width: YapSpace.xs),
                  Expanded(
                    child: _Field(
                      controller: widget.controller,
                      focus: widget.focus,
                      enabled: enabled,
                      hint: widget.hint,
                      onChanged: (v) {
                        if (widget.editing == null) widget.onChanged(v);
                      },
                    ),
                  ),
                  const SizedBox(width: YapSpace.xs),
                  ListenableBuilder(
                    listenable: widget.controller,
                    builder: (context, _) {
                      final hasText =
                          widget.controller.text.trim().isNotEmpty ||
                          widget.editing != null;
                      if (!hasText) {
                        // Reserved for the mic, so the row does not jump when the first letter lands.
                        return widget.micSlotBuilder?.call(context) ?? microphone;
                      }
                      return GlowSendButton(
                        icon: Icons.arrow_upward,
                        active: enabled,
                        tooltip: ChatStrings.sendTooltip,
                        onPressed: enabled ? _send : null,
                      );
                    },
                  ),
                ],
              ),
              ),
            ],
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
    required this.onChanged,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final bool enabled;
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final pill = BorderRadius.circular(YapRadius.pill);
    return Semantics(
      label: hint,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => Stack(
          alignment: Alignment.centerLeft,
          children: [
            TextField(
              controller: controller,
              focusNode: focus,
              enabled: enabled,
              minLines: 1,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              textCapitalization: TextCapitalization.sentences,
              onChanged: onChanged,
              decoration: InputDecoration(
                filled: true,
                fillColor: c.surfaceRaised,
                contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                border: OutlineInputBorder(borderRadius: pill, borderSide: BorderSide(color: c.border.withValues(alpha: 0.4))),
                enabledBorder: OutlineInputBorder(borderRadius: pill, borderSide: BorderSide(color: c.border.withValues(alpha: 0.4))),
                focusedBorder: OutlineInputBorder(borderRadius: pill, borderSide: BorderSide(color: c.accent, width: 2)),
              ),
            ),
            if (controller.text.isEmpty)
              Positioned(
                left: YapSpace.lg,
                right: YapSpace.lg,
                child: IgnorePointer(child: ExcludeSemantics(child: Text(hint, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: c.textMuted)))),
              ),
          ],
        ),
      ),
    );
  }
}

class _PlusButton extends StatelessWidget {
  const _PlusButton({required this.enabled, required this.onSelected});
  final bool enabled;
  final ValueChanged<AttachKind> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return PopupMenuButton<AttachKind>(
      tooltip: ChatStrings.attachTooltip,
      enabled: enabled,
      onSelected: onSelected,
      itemBuilder: (context) => [
        const PopupMenuItem(
          value: AttachKind.photo,
          child: Text(MediaStrings.attachPhotoOrVideo),
        ),
        if (isTouchPlatform || (kIsWeb && ScreenClass.of(context) != ScreenClass.expanded))
          const PopupMenuItem(value: AttachKind.camera, child: Text(MediaStrings.attachCamera)),
        const PopupMenuItem(
          value: AttachKind.file,
          child: Text(MediaStrings.attachFile),
        ),
      ],
      child: Container(
        width: YapSpace.tapTarget,
        height: YapSpace.tapTarget,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: c.surfaceRaised,
        ),
        child: Icon(Icons.add, color: enabled ? c.accent : c.textMuted),
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({
    required this.label,
    required this.line,
    required this.closeTooltip,
    required this.onClose,
  });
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
          color: c.surface,
          borderRadius: BorderRadius.circular(YapRadius.md),
          border: Border(left: BorderSide(color: c.accent, width: 3)),
        ),
        child: Row(
          children: [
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
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: closeTooltip,
              icon: const Icon(Icons.close),
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}

class _FileChip extends StatelessWidget {
  const _FileChip({required this.name});
  final String name;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Semantics(
      label: '$name. ${ChatStrings.sending}',
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          YapSpace.sm,
          YapSpace.xs,
          YapSpace.md,
          YapSpace.xs,
        ),
        decoration: BoxDecoration(
          color: c.surfaceRaised,
          borderRadius: BorderRadius.circular(YapRadius.pill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.attach_file, size: 16, color: c.textMuted),
            const SizedBox(width: YapSpace.xs),
            Flexible(
              child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: YapSpace.sm),
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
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
        alignment: Alignment.centerRight,
        child: Container(
          padding: const EdgeInsets.only(
            left: YapSpace.md,
            right: YapSpace.xxs,
          ),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(YapRadius.pill),
            border: Border.all(color: c.divider),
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
                child: const Text(ChatStrings.undo),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
