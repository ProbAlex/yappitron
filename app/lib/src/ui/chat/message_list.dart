// The scrolling part of a chat: the rows from chat_timeline.dart, newest at the bottom. The list is
// reversed, so the bottom stays where it is when a message arrives. Rows that are not built yet
// (far off screen) are found by jumping towards them, so a reply can scroll to its original.

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../groups/group_messages.dart';
import '../strings/chat.dart';
import '../theme/glass_bar.dart';
import '../theme/theme.dart';
import 'chat_timeline.dart';
import 'message_bubble.dart';
import 'typing_ghost.dart';

/// Rough height of one row, used to jump towards a row that is not built yet.
const double _estimatedRowHeight = 72;

class ChatMessageList extends StatefulWidget {
  const ChatMessageList({
    super.key,
    required this.app,
    required this.conversation,
    required this.controller,
    required this.entries,
    required this.topPadding,
    required this.highlightSeq,
    required this.enterSeqs,
    required this.crossfadeSeqs,
    required this.replyTarget,
    required this.onRetry,
    this.bottomPadding = 0,
  });

  final YapApp app;
  final Conversation conversation;
  final ScrollController controller;

  /// Oldest first, as built by [buildTimeline].
  final List<TimelineEntry> entries;

  /// Room for the header that floats over the top of the list.
  final double topPadding;
  final int? highlightSeq;

  /// Sequence numbers of rows that spring in this time (new messages).
  final Set<int> enterSeqs;

  /// Sequence numbers that fade in over a typing preview.
  final Set<int> crossfadeSeqs;
  final ChatMessage? Function(int seq) replyTarget;
  final void Function(FailedEntry entry) onRetry;

  /// Extra room under the newest row, for an overlay such as the Sent / Undo pill.
  final double bottomPadding;

  @override
  State<ChatMessageList> createState() => ChatMessageListState();
}

class ChatMessageListState extends State<ChatMessageList> {
  /// Built row contexts by row key, so reveal/scrollToSeq can bring a row into view without a
  /// GlobalKey (and its global registry) for every item.
  final Map<String, BuildContext> _rowContexts = {};
  List<TimelineEntry>? _lastEntries;
  int _lastEntriesLength = -1;
  String? _lastFirstKey;
  String? _lastLastKey;
  Map<String, int> _indexByKey = const {};

  static String keyOf(TimelineEntry e) => switch (e) {
    MessageEntry(:final message) => 'm${message.seq}',
    UnreadEntry() => 'unread',
    DayEntry(:final day) => 'd${day.year}-${day.month}-${day.day}',
    SystemEntry(:final message) => 's${message.seq}',
    TyperEntry(:final name) => 't$name',
    FailedEntry(:final id) => 'f$id',
  };

  /// Scroll so that the row keyed [k] is visible, [alignment] 0 at the top and 1 at the bottom.
  void reveal(String k, {double alignment = 0.5}) => _seek(k, 0, alignment);

  /// Scroll to the message [seq] and keep it in view.
  void scrollToSeq(int seq) => reveal('m$seq');

  void _seek(String k, int tries, double alignment) {
    if (!mounted) return;
    final ctx = _rowContexts[k];
    if (ctx != null && ctx.mounted) {
      Scrollable.ensureVisible(
        ctx,
        alignment: alignment,
        duration: YapMotion.duration(context, YapMotion.medium),
      );
      return;
    }
    final scroll = widget.controller;
    final index = widget.entries.indexWhere((e) => keyOf(e) == k);
    if (tries > 80 || index < 0 || !scroll.hasClients) return;
    // The list is reversed: the newest row is index 0 and offsets grow towards the past.
    final fromBottom =
        (widget.entries.length - 1 - index) * _estimatedRowHeight;
    final max = scroll.position.maxScrollExtent;
    final viewport = scroll.position.viewportDimension;
    final double target = tries == 0
        ? fromBottom.clamp(0.0, max)
        : (scroll.offset +
                  (fromBottom > scroll.offset ? 1 : -1) * viewport * 0.8)
              .clamp(0.0, max);
    if (target != scroll.offset) scroll.jumpTo(target);
    SchedulerBinding.instance.addPostFrameCallback(
      (_) => _seek(k, tries + 1, alignment),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.entries;
    // Keys map to their index in the reversed list, so inserting a message keeps existing rows
    // (and their state) instead of rebuilding every visible row.
    final firstKey = entries.isEmpty ? null : keyOf(entries.first);
    final lastKey = entries.isEmpty ? null : keyOf(entries.last);
    if (!identical(entries, _lastEntries) ||
        entries.length != _lastEntriesLength ||
        firstKey != _lastFirstKey ||
        lastKey != _lastLastKey) {
      _lastEntries = entries;
      _lastEntriesLength = entries.length;
      _lastFirstKey = firstKey;
      _lastLastKey = lastKey;
      _indexByKey = <String, int>{
        for (var i = 0; i < entries.length; i++)
          keyOf(entries[i]): entries.length - 1 - i,
      };
    }
    final indexByKey = _indexByKey;
    return LayoutBuilder(
      builder: (context, constraints) => ListView.builder(
        controller: widget.controller,
        reverse: true,
        padding: EdgeInsets.fromLTRB(
          YapSpace.md,
          widget.topPadding + YapSpace.sm,
          YapSpace.md,
          YapSpace.md + widget.bottomPadding,
        ),
        itemCount: entries.length,
        findChildIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          return indexByKey[key.value];
        },
        itemBuilder: (context, i) {
          final e = entries[entries.length - 1 - i];
          final k = keyOf(e);
          final Widget row = switch (e) {
            DayEntry(:final label) => _DayChip(label: label),
            UnreadEntry(:final count) => _UnreadDivider(count: count),
            SystemEntry(:final message) => SystemLine(text: message.text),
            TyperEntry t => TyperRow(entry: t),
            FailedEntry f => FailedRow(
                text: f.text,
                onRetry: () => widget.onRetry(f),
              ),
            MessageEntry row => MessageRow(
                app: widget.app,
                conversation: widget.conversation,
                entry: row,
                columnWidth: constraints.maxWidth,
                highlighted: widget.highlightSeq == row.message.seq,
                replyTo: row.message.rp == null
                    ? null
                    : widget.replyTarget(row.message.rp!),
                animate: widget.crossfadeSeqs.contains(row.message.seq)
                    ? EnterMotion.crossfade
                    : widget.enterSeqs.contains(row.message.seq)
                    ? EnterMotion.spring
                    : EnterMotion.none,
              ),
          };
          return _RowAnchor(
            key: ValueKey(k),
            anchorKey: k,
            registry: _rowContexts,
            // Each row repaints on its own when a new message or typing preview changes it.
            child: RepaintBoundary(child: row),
          );
        },
      ),
    );
  }
}

/// Registers the built row's context for [ChatMessageListState.reveal], without a GlobalKey.
class _RowAnchor extends StatefulWidget {
  const _RowAnchor({
    super.key,
    required this.anchorKey,
    required this.registry,
    required this.child,
  });

  final String anchorKey;
  final Map<String, BuildContext> registry;
  final Widget child;

  @override
  State<_RowAnchor> createState() => _RowAnchorState();
}

class _RowAnchorState extends State<_RowAnchor> {
  @override
  void initState() {
    super.initState();
    widget.registry[widget.anchorKey] = context;
  }

  @override
  void didUpdateWidget(_RowAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.anchorKey != widget.anchorKey) {
      if (oldWidget.registry[oldWidget.anchorKey] == context) {
        oldWidget.registry.remove(oldWidget.anchorKey);
      }
      widget.registry[widget.anchorKey] = context;
    }
  }

  @override
  void dispose() {
    if (widget.registry[widget.anchorKey] == context) {
      widget.registry.remove(widget.anchorKey);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _DayChip extends StatelessWidget {
  const _DayChip({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: YapSpace.md),
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(YapRadius.pill),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: YapSpace.md,
              vertical: YapSpace.xxs + 2,
            ),
            color: GlassBar.blurAllowed(context)
                ? c.surface.withValues(alpha: 0.78)
                : c.surface,
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: c.textMuted),
            ),
          ),
        ),
      ),
    );
  }
}

class _UnreadDivider extends StatelessWidget {
  const _UnreadDivider({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final style = Theme.of(context).textTheme.labelMedium
        ?.copyWith(color: c.accent, fontWeight: FontWeight.w600);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: YapSpace.sm),
      child: Row(
        children: [
          Expanded(child: Divider(color: c.accent.withValues(alpha: 0.4))),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm),
            child: Semantics(
              liveRegion: false,
              child: Text(ChatStrings.newMessages(count), style: style),
            ),
          ),
          Expanded(child: Divider(color: c.accent.withValues(alpha: 0.4))),
        ],
      ),
    );
  }
}
