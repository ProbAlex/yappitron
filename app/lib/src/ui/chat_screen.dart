// One conversation: the header over the messages, the banners, the composer, and the state that
// ties them (reply, edit, a message that failed to send, the Sent / Undo pill, the jump to the
// latest). The screen is the chat's [ChatActions]; see ui/chat/ for the parts.

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../state/app_state.dart';
import '../state/models.dart';
import 'chat/chat_banners.dart';
import 'chat/chat_controller.dart';
import 'chat/chat_header.dart';
import 'chat/chat_timeline.dart';
import 'chat/composer.dart';
import 'chat/message_list.dart';
import 'chat/pinned_messages_sheet.dart';
import 'chat/voice_playback.dart';
import 'groups/group_chrome.dart';
import 'home/chat_actions_ui.dart';
import 'strings/chat_actions.dart';
import 'media/links.dart';
import 'strings/groups.dart';
import 'strings/chat.dart';
import 'theme/glass_bar.dart';
import 'theme/theme.dart';
import 'theme/widgets.dart';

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

/// How far up the list the person may scroll before the jump-to-latest button appears.
const double _jumpThreshold = 240;

/// How long the "Sent / Undo" pill stays up.
const Duration _undoFor = Duration(seconds: 5);

class _ChatScreenState extends State<ChatScreen> implements ChatActions {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  final _listKey = GlobalKey<ChatMessageListState>();
  final _headerKey = GlobalKey();
  late final _voicePlayback = VoicePlayback(app, widget.conversationId);

  YapApp get app => widget.app;

  // Unread divider: worked out when the chat opens, before it is marked read.
  int? _firstUnread;
  int _unreadAtOpen = 0;

  // Animation: rows that arrive after the chat opened, each shown once.
  int _openMaxSeq = 0;
  final Set<int> _seenSeqs = {};
  Set<String> _typingBefore = const {};

  // Reply and edit.
  ChatMessage? _replyTo;
  ChatMessage? _editing;
  String? _draftBeforeEdit;

  // Highlight after a jump to a quoted message.
  int? _highlightSeq;
  Timer? _highlightTimer;

  // Messages that did not send, kept for Retry.
  final List<FailedEntry> _failed = [];
  final Map<int, int?> _failedReply = {};
  int _failedId = 0;

  // The Sent / Undo pill.
  int? _undoSeq;
  Timer? _undoTimer;

  // Jump to latest.
  final _showJump = ValueNotifier<bool>(false);
  int _seqWhenLeft = 0;

  double _headerHeight = 0;
  bool _measuringHeader = false;

  @override
  void initState() {
    super.initState();
    app.openConversationId = widget.conversationId;
    final c = app.conversation(widget.conversationId);
    if (c != null) {
      final visible = visibleMessages(c.messages, app.isHiddenFromBlocked);
      _unreadAtOpen = c.unread;
      _firstUnread = firstUnreadSeq(visible, c.unread);
      _openMaxSeq = c.messages.isEmpty ? 0 : c.messages.last.seq;
      _seenSeqs.addAll(c.messages.map((m) => m.seq));
      // Marking read notifies the app. On the wide two-pane layout this screen is built inside
      // the home screen's build, so wait for the frame instead of notifying mid-build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && c.unread > 0) app.markRead(c);
      });
    }
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _firstUnread == null) return;
      _listKey.currentState?.reveal('unread', alignment: 0.15);
    });
  }

  @override
  void dispose() {
    if (app.openConversationId == widget.conversationId) {
      app.openConversationId = null;
    }
    _highlightTimer?.cancel();
    _undoTimer?.cancel();
    _scroll.removeListener(_onScroll);
    _showJump.dispose();
    _text.dispose();
    _scroll.dispose();
    _focus.dispose();
    _voicePlayback.dispose();
    super.dispose();
  }

  void _onScroll() {
    final away = _scroll.hasClients && _scroll.offset > _jumpThreshold;
    if (away == _showJump.value) return;
    if (away) {
      final c = app.conversation(widget.conversationId);
      _seqWhenLeft = c == null || c.messages.isEmpty ? 0 : c.messages.last.seq;
    }
    _showJump.value = away;
  }

  void _jumpToLatest() {
    _scroll.animateTo(
      0,
      duration: YapMotion.duration(context, YapMotion.medium),
      curve: YapMotion.standard,
    );
  }

  // ------------------------------------------------------------ ChatActions

  @override
  void startReply(ChatMessage m) {
    setState(() {
      _replyTo = m;
    });
    _focus.requestFocus();
  }

  @override
  void startEdit(ChatMessage m) {
    if (!app.canEdit(m)) {
      _toast(ChatStrings.editClosed);
      return;
    }
    setState(() {
      _draftBeforeEdit ??= _text.text;
      _editing = m;
      _replyTo = null;
      _text.text = m.text;
      _text.selection = TextSelection.collapsed(offset: m.text.length);
    });
    _focus.requestFocus();
  }

  @override
  void scrollToSeq(int seq) {
    _listKey.currentState?.scrollToSeq(seq);
    _highlightTimer?.cancel();
    setState(() => _highlightSeq = seq);
    _highlightTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _highlightSeq = null);
    });
  }

  @override
  void react(ChatMessage m, String emoji) {
    final c = app.conversation(widget.conversationId);
    if (c == null) return;
    final next = nextReaction(m, emoji, app.username);
    app.setReaction(c.id, m.seq, next).catchError((Object e) {
      if (e is MessageActionException) _toast(e.message);
    });
  }

  // ------------------------------------------------------------ helpers

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _cancelEdit() {
    final draft = _draftBeforeEdit ?? '';
    setState(() {
      _editing = null;
      _draftBeforeEdit = null;
      _text.text = draft;
      _text.selection = TextSelection.collapsed(offset: draft.length);
    });
    final c = app.conversation(widget.conversationId);
    if (c != null) app.onDraftChanged(c, draft);
  }

  void _onFailed(String text, int? replyToSeq) {
    final id = ++_failedId;
    setState(() {
      _failed.add(FailedEntry(id, text));
      _failedReply[id] = replyToSeq;
    });
  }

  Future<void> _retry(Conversation c, FailedEntry f) async {
    final reply = _failedReply[f.id];
    setState(() => _failed.removeWhere((e) => e.id == f.id));
    try {
      await app.sendMessage(c, f.text, replyToSeq: reply);
      _failedReply.remove(f.id);
    } on Exception {
      if (!mounted) return;
      setState(() => _failed.add(f));
    }
  }

  void _onSentUndoable(int seq) {
    _undoTimer?.cancel();
    setState(() => _undoSeq = seq);
    _undoTimer = Timer(_undoFor, () {
      if (mounted) setState(() => _undoSeq = null);
    });
  }

  Future<void> _undo(Conversation c) async {
    final seq = _undoSeq;
    if (seq == null) return;
    _undoTimer?.cancel();
    setState(() => _undoSeq = null);
    try {
      await app.undoSend(c.id, seq);
    } on MessageActionException catch (e) {
      _toast(e.message);
    }
  }

  String _dayLabel(DateTime day) => dayLabelFor(day, DateTime.now());

  void _measureHeader() {
    if (_measuringHeader) return;
    _measuringHeader = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measuringHeader = false;
      final h = _headerKey.currentContext?.size?.height;
      if (!mounted || h == null || h == _headerHeight) return;
      setState(() => _headerHeight = h);
    });
  }

  // ------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final c = app.conversation(widget.conversationId);
        if (c == null) {
          return const Scaffold(
            body: YapEmptyState(
              icon: Icons.chat_bubble_outline,
              title: ChatStrings.gone,
              message: '',
            ),
          );
        }
        if (app.openConversationId == c.id && c.unread > 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) => app.markRead(c));
        }
        final body = _body(context, c);
        return Scaffold(body: body);
      },
    );
  }

  Widget _body(BuildContext context, Conversation c) {
    final visible = visibleMessages(c.messages, app.isHiddenFromBlocked);
    final typers = [
      for (final t in c.typers.values)
        if (!app.blockedUsernames.contains(t.sender)) t,
    ];
    final typerEntries = [
      for (final t in typers)
        TyperEntry(
          name: t.sender,
          text: t.text,
          indicator: t.indicator,
          showName: c.isGroup,
        ),
    ];

    // Who was typing before this build, so the message that replaces a preview fades in over it.
    final typingNow = {for (final t in typers) t.sender};
    final solidified = {
      for (final m in visible)
        if (!m.mine && m.seq > _openMaxSeq && !_seenSeqs.contains(m.seq) && _typingBefore.contains(m.sender)) m.seq,
    };
    final enter = {
      for (final m in visible)
        if (m.seq > _openMaxSeq && !_seenSeqs.contains(m.seq) && !solidified.contains(m.seq)) m.seq,
    };
    _seenSeqs.addAll(enter);
    _seenSeqs.addAll(solidified);
    _typingBefore = typingNow;

    final entries = buildTimeline(
      visible: visible,
      isGroup: c.isGroup,
      firstUnread: _firstUnread,
      unread: _unreadAtOpen,
      typers: typerEntries,
      failed: _failed,
      dayLabel: _dayLabel,
    );

    final blocked = !c.isGroup && app.isBlocked(c.peer);
    final enabled = c.state == ConversationState.joined && !c.stale && !blocked;
    final hasRows = entries.isNotEmpty;
    // The server says there are messages but none are held here yet: the history is loading.
    final loading = !hasRows && c.lastSeq > 0;
    final pins = app.pinnedMessages(c.id);
    // Wait for the measured header before drawing the bar, so it is never placed at an
    // unmeasured top for a frame, and the list padding includes the bar exactly when it shows.
    final showPins = pins.isNotEmpty && _headerHeight > 0;
    _measureHeader();

    final messages = loading
        ? const ChatSkeleton()
        : !hasRows
        ? EmptyChat(group: c.isGroup)
        : ChatMessageList(
            key: _listKey,
            app: app,
            conversation: c,
            controller: _scroll,
            entries: entries,
            topPadding: _headerHeight + (showPins ? kPinnedBarHeight : 0),
            highlightSeq: _highlightSeq,
            enterSeqs: enter,
            crossfadeSeqs: solidified,
            replyTarget: (seq) => c.messageAt(seq),
            onRetry: (f) => _retry(c, f),
            // Keep the newest bubble clear of the Sent / Undo pill while it is up.
            bottomPadding: _undoSeq != null ? YapSpace.tapTarget + YapSpace.sm : 0,
          );

    // Count of messages that came in below the view since the person scrolled up.
    final away = _showJump.value
        ? visible.where((m) => !m.mine && m.seq > _seqWhenLeft).length
        : 0;

    return ChatActionsScope(
      actions: this,
      child: VoicePlaybackScope(
      playback: _voicePlayback,
      child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: YapLayout.maxChatWidth),
        child: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(child: RepaintBoundary(child: messages)),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: RepaintBoundary(
                      child: KeyedSubtree(
                        key: _headerKey,
                        child: ChatHeader(
                          app: app,
                          conversation: c,
                          embedded: widget.embedded,
                          typers: typers,
                        ),
                      ),
                    ),
                  ),
                  if (showPins)
                    Positioned(
                      top: _headerHeight,
                      left: 0,
                      right: 0,
                      child: RepaintBoundary(
                        child: PinnedMessagesBar(
                          app: app,
                          conversation: c,
                          messages: pins,
                        ),
                      ),
                    ),
                  Positioned(
                    right: YapSpace.lg,
                    bottom: YapSpace.md,
                    child: _JumpButton(visible: _showJump, unread: away, onPressed: _jumpToLatest),
                  ),
                  if (_undoSeq != null)
                    Positioned(
                      left: YapSpace.md,
                      right: YapSpace.md,
                      bottom: 0,
                      child: UndoPill(onUndo: () => _undo(c)),
                    ),
                ],
              ),
            ),
            if (blocked)
              Row(
                children: [
                  Expanded(child: NoticeBar(text: ChatActionStrings.blockedNotice(c.peer))),
                  TextButton(onPressed: () => unblockFromChat(context, app, c), child: const Text(ChatActionStrings.unblock)),
                ],
              )
            else if (c.state == ConversationState.invited)
              c.isGroup
                  ? GroupInviteBanner(app: app, conversation: c)
                  : RequestBar(app: app, conversation: c),
            if (c.stale)
              c.isGroup
                  ? const GroupRemovedBanner()
                  : StaleBar(app: app, conversation: c),
            if (c.state == ConversationState.declined) const NoticeBar(text: ChatStrings.declinedBanner),
            // Fixed-height slot so the busy bar appearing never moves the composer.
            SizedBox(
              height: 4,
              child: app.busy.contains(c.id) ? const LinearProgressIndicator(minHeight: 4) : null,
            ),
            ValueListenableBuilder<PendingPreview?>(
              valueListenable: app.pendingPreview,
              builder: (context, pending, _) => pending == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(YapSpace.md, YapSpace.xs, YapSpace.md, 0),
                      child: PreviewBuildingChip(pending: pending),
                    ),
            ),
            ChatComposer(
              app: app,
              conversation: c,
              controller: _text,
              focus: _focus,
              enabled: enabled,
              hint: c.stale || blocked
                  ? ChatStrings.readOnlyHint
                  : c.state == ConversationState.invited
                  ? ChatStrings.acceptToReply
                  : c.isGroup
                  ? GroupStrings.composerHint
                  : ChatStrings.messageHint(c.peer),
              replyTo: _replyTo,
              editing: _editing,
              onCancelReply: () => setState(() => _replyTo = null),
              onCancelEdit: _cancelEdit,
              onChanged: (v) => app.onDraftChanged(c, v),
              onFailed: _onFailed,
              onSentUndoable: _onSentUndoable,
            ),
          ],
        ),
      ),
      ),
      ),
    );
  }
}

/// The round glass button that brings the view back to the newest message, with a count of what came
/// in while the person was away.
class _JumpButton extends StatelessWidget {
  const _JumpButton({required this.visible, required this.unread, required this.onPressed});
  final ValueListenable<bool> visible;
  final int unread;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return ValueListenableBuilder<bool>(
      valueListenable: visible,
      builder: (context, show, child) => IgnorePointer(
        ignoring: !show,
        child: AnimatedOpacity(
          opacity: show ? 1 : 0,
          duration: YapMotion.duration(context, YapMotion.fast),
          child: AnimatedScale(
            scale: show ? 1 : 0.8,
            duration: YapMotion.duration(context, YapMotion.fast),
            child: child,
          ),
        ),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Semantics(
            button: true,
            label: ChatStrings.jumpToLatest,
            child: Tooltip(
              message: ChatStrings.jumpToLatest,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onPressed,
                  child: ClipOval(
                    child: Container(
                      width: YapSpace.tapTarget,
                      height: YapSpace.tapTarget,
                      decoration: BoxDecoration(
                        color: GlassBar.blurAllowed(context) ? c.surface.withValues(alpha: 0.86) : c.surface,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.divider),
                        boxShadow: [BoxShadow(color: c.text.withValues(alpha: 0.12), blurRadius: 12, offset: const Offset(0, 4))],
                      ),
                      child: Icon(Icons.keyboard_arrow_down, color: c.accent),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (unread > 0)
            Positioned(
              right: -2,
              top: -2,
              child: ExcludeSemantics(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(YapRadius.pill)),
                  child: Text(
                    '$unread',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: c.onAccent, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
