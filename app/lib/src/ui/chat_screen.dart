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
import 'chat/typing_ghost.dart';
import 'chat/voice_playback.dart';
import 'groups/group_chrome.dart';
import 'home/chat_actions_ui.dart';
import 'media/links.dart';
import 'strings/chat.dart';
import 'strings/chat_actions.dart';
import 'strings/groups.dart';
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

class _MetaSignal extends ChangeNotifier {
  void notify() => notifyListeners();
}

class _ChatScreenState extends State<ChatScreen> implements ChatActions {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  final _listKey = GlobalKey<ChatMessageListState>();
  final _headerKey = GlobalKey();
  final _pinsKey = GlobalKey();
  late VoicePlayback _voicePlayback = VoicePlayback(app, widget.conversationId);

  final _metaSignal = _MetaSignal();
  late Listenable _listenable;
  Object? _lastMetaKey;
  bool _markReadScheduled = false;

  YapApp get app => widget.app;

  // Unread divider: worked out when the chat opens, before it is marked read.
  int? _firstUnread;
  int _unreadAtOpen = 0;

  // Animation: rows that arrive after the chat opened, each shown once.
  int _openMaxSeq = 0;
  final Set<int> _seenSeqs = {};
  final Map<String, DateTime> _recentTypers = {};

  // Memoized timeline and pinned-message projections.
  Object? _timelineCacheKey;
  List<ChatMessage> _cachedVisible = const [];
  List<TimelineEntry> _cachedEntries = const [];
  Object? _pinsCacheKey;
  List<ChatMessage> _cachedPins = const [];
  int _failedRevision = 0;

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
  double _pinsBarHeight = 0;
  bool _measuringPinsBar = false;

  Object? _convMetaKey(Conversation? c) {
    if (c == null) return null;
    final pref = app.settings.prefOf(c.id);
    return (
      c.revision,
      c.unread,
      c.state,
      c.stale,
      c.messagesLoaded,
      c.lastSeq,
      c.recvSeq,
      c.sentRead,
      pref.pinnedAt,
      pref.muteUntil,
      pref.markedUnread,
      pref.deletedUpTo,
    );
  }

  void _attachListeners() {
    _listenable = Listenable.merge([
      app.messagesChanges(widget.conversationId),
      app.rootChanges,
      _metaSignal,
    ]);
    _lastMetaKey = _convMetaKey(app.conversation(widget.conversationId));
    app.chatListChanges.addListener(_onChatListChanged);
    app.typingChanges(widget.conversationId).addListener(_onTypingSignal);
  }

  void _detachListeners(YapApp targetApp, String convId) {
    targetApp.chatListChanges.removeListener(_onChatListChanged);
    targetApp.typingChanges(convId).removeListener(_onTypingSignal);
  }

  void _onChatListChanged() {
    if (!mounted) return;
    final next = _convMetaKey(app.conversation(widget.conversationId));
    if (next != _lastMetaKey) {
      _lastMetaKey = next;
      _metaSignal.notify();
    }
  }

  void _onTypingSignal() {
    final c = app.conversation(widget.conversationId);
    if (c == null) return;
    final now = DateTime.now();
    for (final t in c.typers.values) {
      if (!app.blockedUsernames.contains(t.sender)) {
        _recentTypers[t.sender] = now;
      }
    }
  }

  void _scheduleMarkRead() {
    if (_markReadScheduled) return;
    _markReadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _markReadScheduled = false;
      if (!mounted) return;
      final latest = app.conversation(widget.conversationId);
      if (latest != null && app.openConversationId == latest.id) {
        app.markRead(latest);
      }
    });
  }

  void _initConversation() {
    app.openConversationId = widget.conversationId;
    unawaited(app.ensureMessagesLoaded(widget.conversationId));
    _timelineCacheKey = null;
    _pinsCacheKey = null;
    _pinsBarHeight = 0;
    _seenSeqs.clear();
    _recentTypers.clear();
    final c = app.conversation(widget.conversationId);
    if (c != null) {
      final visible = visibleMessages(c.messages, app.isHiddenFromBlocked);
      _unreadAtOpen = c.unread;
      _firstUnread = firstUnreadSeq(visible, c.unread);
      _openMaxSeq = c.messages.isEmpty ? 0 : c.messages.last.seq;
      _seenSeqs.addAll(c.messages.map((m) => m.seq));
      _onTypingSignal();
      // Marking read notifies the app. On the wide two-pane layout this screen is built inside
      // the home screen's build, so wait for the frame instead of notifying mid-build.
      _scheduleMarkRead();
    } else {
      _unreadAtOpen = 0;
      _firstUnread = null;
      _openMaxSeq = 0;
    }
  }

  @override
  void initState() {
    super.initState();
    _initConversation();
    _attachListeners();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _firstUnread == null) return;
      _listKey.currentState?.reveal('unread', alignment: 0.15);
    });
  }

  @override
  void didUpdateWidget(ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app ||
        oldWidget.conversationId != widget.conversationId) {
      _detachListeners(oldWidget.app, oldWidget.conversationId);
      if (oldWidget.app.openConversationId == oldWidget.conversationId) {
        oldWidget.app.openConversationId = null;
      }
      _voicePlayback.dispose();
      _voicePlayback = VoicePlayback(app, widget.conversationId);
      _initConversation();
      _attachListeners();
    }
  }

  @override
  void dispose() {
    _detachListeners(app, widget.conversationId);
    _metaSignal.dispose();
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
      _failedRevision++;
    });
  }

  Future<void> _retry(Conversation c, FailedEntry f) async {
    final reply = _failedReply[f.id];
    setState(() {
      _failed.removeWhere((e) => e.id == f.id);
      _failedRevision++;
    });
    try {
      await app.sendMessage(c, f.text, replyToSeq: reply);
      _failedReply.remove(f.id);
    } on Exception {
      if (!mounted) return;
      setState(() {
        _failed.add(f);
        _failedRevision++;
      });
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

  void _measurePinsBar() {
    if (_measuringPinsBar) return;
    _measuringPinsBar = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measuringPinsBar = false;
      final h = _pinsKey.currentContext?.size?.height;
      if (!mounted || h == null || h == _pinsBarHeight) return;
      setState(() => _pinsBarHeight = h);
    });
  }

  // ------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final c = app.conversation(widget.conversationId);
        if (c == null) {
          return Scaffold(
            appBar: widget.embedded ? null : AppBar(),
            body: const YapEmptyState(
              icon: Icons.chat_bubble_outline,
              title: ChatStrings.gone,
              message: '',
            ),
          );
        }
        if (app.openConversationId == c.id &&
            (c.unread > 0 ||
                app.settings.prefOf(c.id).markedUnread ||
                c.recvSeq > c.sentRead)) {
          _scheduleMarkRead();
        }
        final body = _body(context, c);
        return Scaffold(body: body);
      },
    );
  }

  Widget _body(BuildContext context, Conversation c) {
    final now = DateTime.now();
    final dayKey = (now.year, now.month, now.day);
    final blockedKey = (app.blockedUsernames.toList()..sort()).join(',');
    final timelineKey = (
      c.id,
      c.revision,
      c.messages.length,
      c.isGroup,
      blockedKey,
      _firstUnread,
      _unreadAtOpen,
      _failedRevision,
      dayKey,
    );
    final timelineChanged = _timelineCacheKey != timelineKey;
    if (timelineChanged) {
      _timelineCacheKey = timelineKey;
      _cachedVisible = visibleMessages(c.messages, app.isHiddenFromBlocked);
      _cachedEntries = buildTimeline(
        visible: _cachedVisible,
        isGroup: c.isGroup,
        firstUnread: _firstUnread,
        unread: _unreadAtOpen,
        typers: const [],
        failed: _failed,
        dayLabel: (day) => dayLabelFor(day, now),
      );
    }
    final visible = _cachedVisible;
    final entries = _cachedEntries;

    // Messages that replace a recent live typing draft fade in over it instead of springing.
    final solidified = <int>{};
    final enter = <int>{};
    if (timelineChanged) {
      for (var i = visible.length - 1; i >= 0; i--) {
        final m = visible[i];
        if (m.seq <= _openMaxSeq) break;
        if (_seenSeqs.contains(m.seq)) continue;
        final typedAt = _recentTypers[m.sender];
        final wasTyping = !m.mine &&
            (c.typers.containsKey(m.sender) ||
                (typedAt != null &&
                    now.difference(typedAt) < const Duration(seconds: 7)));
        if (wasTyping) {
          solidified.add(m.seq);
          _recentTypers.remove(m.sender);
        } else {
          enter.add(m.seq);
        }
      }
      _seenSeqs.addAll(enter);
      _seenSeqs.addAll(solidified);
    }

    final blocked = !c.isGroup && app.isBlocked(c.peer);
    final enabled = c.state == ConversationState.joined && !c.stale && !blocked;
    final hasRows = entries.isNotEmpty;
    // The server says there are messages but none are held here yet: the history is loading.
    final loading = !hasRows && (c.lastSeq > 0 || !c.messagesLoaded);
    final pinsKey = (c.id, c.revision, c.messages.length, blockedKey);
    if (_pinsCacheKey != pinsKey) {
      _pinsCacheKey = pinsKey;
      _cachedPins = app.pinnedMessages(c.id);
    }
    final pins = _cachedPins;
    // Wait for the measured header before drawing the bar, so it is never placed at an
    // unmeasured top for a frame, and the list padding includes the bar exactly when it shows.
    final showPins = pins.isNotEmpty && _headerHeight > 0;
    _measureHeader();
    if (showPins) _measurePinsBar();
    final pinsClearance = showPins
        ? (_pinsBarHeight > 0 ? _pinsBarHeight : kPinnedBarHeight)
        : 0.0;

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
            topPadding: _headerHeight + pinsClearance,
            highlightSeq: _highlightSeq,
            enterSeqs: enter,
            crossfadeSeqs: solidified,
            replyTarget: (seq) => c.messageAt(seq),
            onRetry: (f) => _retry(c, f),
            // Keep the newest bubble clear of the Sent / Undo pill while it is up.
            bottomPadding: _undoSeq != null ? YapSpace.tapTarget + YapSpace.sm : 0,
          );

    // Count of messages that came in below the view since the person scrolled up.
    var away = 0;
    if (_showJump.value) {
      for (var i = visible.length - 1; i >= 0; i--) {
        final m = visible[i];
        if (m.seq <= _seqWhenLeft) break;
        if (!m.mine) away++;
      }
    }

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
                        child: KeyedSubtree(
                          key: _pinsKey,
                          child: PinnedMessagesBar(
                            app: app,
                            conversation: c,
                            messages: pins,
                          ),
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
            RepaintBoundary(
              child: _LiveTypersStrip(
                app: app,
                conversationId: c.id,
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

/// Live typing rows scoped to [YapApp.typingChanges] so incoming typing frames (~11 Hz) only
/// repaint this small strip and never rebuild [ChatScreen] or [ChatMessageList].
class _LiveTypersStrip extends StatelessWidget {
  const _LiveTypersStrip({
    required this.app,
    required this.conversationId,
  });

  final YapApp app;
  final String conversationId;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app.typingChanges(conversationId),
      builder: (context, _) {
        final c = app.conversation(conversationId);
        if (c == null || c.typers.isEmpty) return const SizedBox.shrink();
        final typers = [
          for (final t in c.typers.values)
            if (!app.blockedUsernames.contains(t.sender)) t,
        ];
        if (typers.isEmpty) return const SizedBox.shrink();
        return Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              YapSpace.md,
              0,
              YapSpace.md,
              YapSpace.xs,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final t in typers)
                  TyperRow(
                    key: ValueKey('t${t.sender}'),
                    entry: TyperEntry(
                      name: t.sender,
                      text: t.text,
                      indicator: t.indicator,
                      showName: c.isGroup,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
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
      builder: (context, show, child) => ExcludeSemantics(
        excluding: !show,
        child: ExcludeFocus(
          excluding: !show,
          child: IgnorePointer(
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
