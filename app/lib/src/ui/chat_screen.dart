import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import '../state/models.dart';
import 'attachments.dart';
import 'call/call_buttons.dart';
import 'chat/timer_chip.dart';
import 'format.dart';
import 'groups/group_chrome.dart';
import 'strings/groups.dart';
import 'groups/group_messages.dart';
import 'groups/group_text.dart';
import 'home_screen.dart' show isTouchPlatform;
import 'media/layout.dart';
import 'media/links.dart';
import 'receipts/receipt_ticks.dart';
import 'receipts/seen_by.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.app,
    required this.conversationId,
    this.embedded = false,
  });
  final YapApp app;
  final String conversationId;

  /// Shown inside the wide two-pane layout (no back button).
  final bool embedded;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  String? _error;

  YapApp get app => widget.app;

  @override
  void initState() {
    super.initState();
    app.openConversationId = widget.conversationId;
    final c = app.conversation(widget.conversationId);
    if (c != null) app.markRead(c);
  }

  @override
  void dispose() {
    if (app.openConversationId == widget.conversationId) {
      app.openConversationId = null;
    }
    _text.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send(Conversation c) async {
    final text = _text.text;
    if (text.trim().isEmpty) return;
    _text.clear();
    try {
      await app.send(c, text);
      setState(() => _error = null);
    } on ApiException catch (e) {
      _text.text = text; // give the message back so nothing is lost
      setState(() => _error = e.message);
    }
    _focus.requestFocus();
  }

  Future<void> _attach(Conversation c) async {
    try {
      final files = await pickOutgoingFiles();
      if (files.isEmpty || !mounted) return;
      final caption = await confirmSend(context, files, c.peer, _text.text);
      if (caption == null) return;
      if (caption.trim() == _text.text.trim()) _text.clear();
      await app.sendFiles(c, files, caption: caption);
      if (mounted) setState(() => _error = null);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not send the file');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final c = app.conversation(widget.conversationId);
        if (c == null) {
          return const Scaffold(
            body: Center(
              child: Text('This conversation is no longer available'),
            ),
          );
        }
        if (app.openConversationId == c.id && c.unread > 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) => app.markRead(c));
        }
        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: !widget.embedded,
            title: c.isGroup
                ? GroupAppBarTitle(app: app, conversation: c)
                : ChatTimerTitle(name: c.peer, seconds: app.timerSecondsFor(c)),
            actions: [
              CallHeaderActions(app: app, conversation: c),
              ChatMenuButton(app: app, conversation: c),
            ],
          ),
          body: Column(
            children: [
              if (c.state == ConversationState.invited)
                c.isGroup ? GroupInviteBanner(app: app, conversation: c) : _RequestBanner(app: app, conversation: c),
              if (c.stale) c.isGroup ? const GroupRemovedBanner() : _StaleBanner(app: app, conversation: c),
              if (c.state == ConversationState.declined)
                const MaterialBanner(
                  content: Text('This person declined your message request.'),
                  actions: [SizedBox.shrink()],
                ),
              Expanded(
                child: _Messages(app: app, conversation: c, scroll: _scroll),
              ),
              if (app.busy.contains(c.id)) const LinearProgressIndicator(),
              ValueListenableBuilder<PendingPreview?>(
                valueListenable: app.pendingPreview,
                builder: (context, pending, _) => pending == null
                    ? const SizedBox.shrink()
                    : PreviewBuildingChip(pending: pending),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ),
              _Composer(
                controller: _text,
                focus: _focus,
                enabled: c.state == ConversationState.joined && !c.stale,
                hint: c.stale
                    ? 'Read-only'
                    : c.state == ConversationState.invited
                        ? 'Accept the request to reply'
                        : c.isGroup
                            ? GroupStrings.composerHint
                            : 'Message ${c.peer}',
                onChanged: (v) => app.onDraftChanged(c, v),
                onSend: () => _send(c),
                onAttach: () => _attach(c),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// This device is not part of the chat's encryption any more (the account's keys were reset).
class _StaleBanner extends StatelessWidget {
  const _StaleBanner({required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) => MaterialBanner(
    content: Text(
      'Your encryption keys were reset, so this chat is read-only here. '
      'Start a new chat with ${conversation.peer} to talk again.',
    ),
    actions: [
      FilledButton(
        onPressed: () async {
          try {
            await app.startConversation(conversation.peer);
          } on ApiException catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text(e.message)));
            }
          }
        },
        child: const Text('Start a new chat'),
      ),
    ],
  );
}

class _RequestBanner extends StatelessWidget {
  const _RequestBanner({required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) => MaterialBanner(
    content: Text(
      '${conversation.peer} wants to chat. They cannot see when you read this, and live typing is off until you accept.',
    ),
    actions: [
      TextButton(
        onPressed: () => app.decline(conversation),
        child: const Text('Decline'),
      ),
      FilledButton(
        onPressed: () => app.accept(conversation),
        child: const Text('Accept'),
      ),
    ],
  );
}

class _Messages extends StatelessWidget {
  const _Messages({
    required this.app,
    required this.conversation,
    required this.scroll,
  });
  final YapApp app;
  final Conversation conversation;
  final ScrollController scroll;

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final typers = c.typers.values.toList();
    final msgs = c.messages;
    // Newest at the bottom: the list is reversed so the viewport stays anchored there. Who is
    // typing sits below the newest message, one row per person.
    final extra = typers.length;
    return LayoutBuilder(
      builder: (context, constraints) => ListView.builder(
        controller: scroll,
        reverse: true,
        padding: const EdgeInsets.all(12),
        itemCount: msgs.length + extra,
        itemBuilder: (context, i) {
          if (i < extra) {
            final t = typers[i];
            return TypingRow(name: t.sender, draft: t, showName: c.isGroup);
          }
          final idx = msgs.length - 1 - (i - extra);
          final m = msgs[idx];
          if (m.isSystem) return SystemLine(text: m.text);
          final prev = idx > 0 ? msgs[idx - 1] : null;
          // Keyed by the message: a list item must never reuse the state (loaded bytes, video
          // players) of another message that happened to sit in the same slot. In a group the
          // avatar column takes some of the width, so media is sized against what is left.
          final bubble = _Bubble(
            key: ValueKey('msg-${m.seq}'),
            app: app,
            conversation: c,
            message: m,
            showTime: prev == null || m.time.difference(prev.time).inMinutes >= 5,
            columnWidth: constraints.maxWidth - (c.isGroup && !m.mine ? groupAvatarSlot : 0),
          );
          if (!c.isGroup) return bubble;
          final edges = runEdges(msgs, idx);
          return GroupMessageFrame(
            sender: m.sender,
            mine: m.mine,
            showName: edges.showName,
            showAvatar: edges.showAvatar,
            child: bubble,
          );
        },
      ),
    );
  }
}

/// One message. Photos and files, the text (in a bubble), then link cards: each is its own
/// block, aligned to the side the message is on. [columnWidth] is the width of the chat column,
/// which media and bubbles are sized against.
class _Bubble extends StatelessWidget {
  const _Bubble({
    super.key,
    required this.app,
    required this.conversation,
    required this.message,
    required this.showTime,
    required this.columnWidth,
  });
  final YapApp app;
  final Conversation conversation;
  final ChatMessage message;
  final bool showTime;
  final double columnWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mine = message.mine;
    final align = mine ? Alignment.centerRight : Alignment.centerLeft;
    final media = mediaMaxWidth(columnWidth);
    final host = mediaHostFor(app);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showTime)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              shortTime(message.time),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ),
        if (message.attachments.isNotEmpty)
          Align(
            alignment: align,
            child: AttachmentGroup(
              host: host,
              attachments: message.attachments,
              width: media,
              mine: mine,
            ),
          ),
        if (message.text.isNotEmpty)
          Align(
            alignment: align,
            child: Semantics(
              label: '${mine ? 'You' : 'They'} said: ${message.text}',
              child: Container(
                margin: const EdgeInsets.symmetric(vertical: 2),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                constraints: BoxConstraints(
                  maxWidth: columnWidth * kMediaColumnFraction,
                ),
                decoration: BoxDecoration(
                  color: mine
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(18),
                    topRight: const Radius.circular(18),
                    bottomLeft: Radius.circular(mine ? 18 : 4),
                    bottomRight: Radius.circular(mine ? 4 : 18),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Flexible(child: LinkText(message.text, confirmLinks: host.confirmLinks)),
                    ReceiptTicks(conversation: conversation, message: message),
                  ],
                ),
              ),
            ),
          ),
        for (final p in message.previews)
          Align(
            alignment: align,
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 2),
              child: LinkCard(host: host, preview: p, width: media),
            ),
          ),
        // Photos or files without a caption have no bubble to carry the tick.
        if (message.text.isEmpty && mine)
          Align(
            alignment: align,
            child: ReceiptTicks(conversation: conversation, message: message),
          ),
        SeenBySummary(conversation: conversation, message: message),
      ],
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focus,
    required this.enabled,
    required this.hint,
    required this.onChanged,
    required this.onSend,
    required this.onAttach,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final bool enabled;
  final String hint;
  final ValueChanged<String> onChanged;
  final VoidCallback onSend;
  final VoidCallback onAttach;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            IconButton(
              tooltip: 'Attach a photo, video or file',
              onPressed: enabled ? onAttach : null,
              icon: const Icon(Icons.attach_file),
            ),
            Expanded(
              child: Focus(
                // On desktop and web, Enter sends and Shift+Enter adds a line. On phones Enter
                // is a newline and the send button sends.
                onKeyEvent: (node, event) {
                  if (!isTouchPlatform &&
                      event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.enter &&
                      !HardwareKeyboard.instance.isShiftPressed) {
                    onSend();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: TextField(
                  controller: controller,
                  focusNode: focus,
                  enabled: enabled,
                  minLines: 1,
                  maxLines: 5,
                  textCapitalization: TextCapitalization.sentences,
                  onChanged: onChanged,
                  decoration: InputDecoration(
                    labelText: hint,
                    border: const OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(24)),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              tooltip: 'Send',
              onPressed: enabled ? onSend : null,
              icon: const Icon(Icons.send),
            ),
          ],
        ),
      ),
    );
  }
}
