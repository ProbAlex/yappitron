// One message in the chat: its bubble (grouped with its run), the quote of the message it replies
// to, reactions, the time and receipt at the bottom right, and the lines for deleted and unsent
// messages. Photos, files and link cards come from ui/media and attachments.dart.

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../attachments.dart' hide mediaHostFor;
import '../format.dart';
import '../media/layout.dart';
import '../media/links.dart';
import '../media/media_host.dart';
import '../receipts/receipt_ticks.dart';
import '../receipts/seen_by.dart';
import '../strings/chat.dart';
import '../strings/groups.dart';
import '../strings/menu.dart';
import '../strings/pins.dart';
import '../theme/bubble_cluster.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import '../widgets/action_menu.dart';
import 'message_menu.dart';
import 'chat_controller.dart';
import 'chat_extras.dart';
import 'chat_timeline.dart';
import 'voice_note.dart';

/// The widest a text bubble gets, on wide screens.
const double kMaxBubbleWidth = 560;

/// The width a group's avatar column takes in front of someone else's bubble.
const double kAvatarColumn = YapAvatar.small + YapSpace.sm;

/// One message row. [columnWidth] is the width of the chat column; [replyTo] is the message this
/// one quotes, if it is in the chat, and [animate] is how a new row enters.
class MessageRow extends StatelessWidget {
  const MessageRow({
    super.key,
    required this.app,
    required this.conversation,
    required this.entry,
    required this.columnWidth,
    required this.highlighted,
    required this.replyTo,
    this.animate = EnterMotion.none,
  });

  final YapApp app;
  final Conversation conversation;
  final MessageEntry entry;
  final double columnWidth;
  final bool highlighted;

  /// The quoted message when [ChatMessage.rp] points at one that is still here.
  final ChatMessage? replyTo;
  final EnterMotion animate;

  @override
  Widget build(BuildContext context) {
    final m = entry.message;
    final c = context.yap;
    final mine = m.mine;
    final group = conversation.isGroup;
    final gap = BubbleCluster.gapBefore(entry.position);
    final body = YapMenuTarget(
      entriesBuilder: () => (m.sendStatus == MessageSendStatus.sending || m.seq <= 0)
          ? _pendingMessageMenu(context, app, conversation, m)
          : messageMenu(context, app, conversation, m),
      transparentLift: true,
      showMoreButton: ScreenClass.of(context) == ScreenClass.expanded,
      child: _body(context),
    );

    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (group && !mine)
          SizedBox(
            width: kAvatarColumn,
            child: entry.showAvatar
                ? Padding(
                    padding: const EdgeInsets.only(right: YapSpace.sm),
                    child: YapAvatar(name: m.sender, size: YapAvatar.small),
                  )
                : null,
          ),
        Expanded(
          child: Column(
            crossAxisAlignment: mine
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (entry.showName && !mine)
                Padding(
                  padding: const EdgeInsets.only(
                    left: YapSpace.xs,
                    bottom: YapSpace.xxs,
                  ),
                  child: Text(
                    m.sender,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: memberColorFor(c, m.sender),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              body,
            ],
          ),
        ),
      ],
    );

    return Padding(
      padding: EdgeInsets.only(top: gap),
      // Keep tree structure constant across `animate` (spring -> none) and
      // `highlighted` (true <-> false) transitions so stateful media children
      // (VideoCard, ImageTile, VoiceNote) never unmount and lose state.
      child: _Enter(
        motion: animate,
        child: _HighlightSurface(highlighted: highlighted, child: row),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final m = entry.message;
    final mine = m.mine;
    final c = context.yap;
    final host = mediaHostFor(app);
    final media = mediaMaxWidth(columnWidth);
    final maxBubble = math.min(
      kMaxBubbleWidth,
      columnWidth * kMediaColumnFraction,
    );
    final align = mine ? Alignment.centerRight : Alignment.centerLeft;

    if (m.retracted) {
      return Align(
        alignment: align,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: YapSpace.xxs),
          child: Semantics(
            label: ChatStrings.deleted,
            child: ExcludeSemantics(
              child: Text(
                ChatStrings.deleted,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(fontStyle: FontStyle.italic, color: c.textMuted),
              ),
            ),
          ),
        ),
      );
    }

    final hasText = m.text.isNotEmpty;
    final reactions = reactionCounts(m.reactions);
    final meta = entry.lastInRun || m.pinned;
    return Column(
      crossAxisAlignment: mine
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!hasText && m.rp != null)
          Align(
            alignment: align,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxBubble),
              child: _Quote(
                original: replyTo,
                mine: mine,
                onBubble: false,
                onTap: replyTo == null
                    ? null
                    : () => ChatActionsScope.maybeOf(context)
                        ?.scrollToSeq(replyTo!.seq),
              ),
            ),
          ),
        for (final voice in m.attachments.where((a) => a.isVoice))
          Align(alignment: align, child: VoiceNote(
            key: ValueKey(voice.id), app: app, conversationId: conversation.id, message: m, attachment: voice, width: media,
          )),
        if (m.attachments.any((a) => !a.isVoice))
          Align(
            alignment: align,
            child: Padding(
              padding: const EdgeInsets.only(bottom: YapSpace.xxs),
              child: AttachmentGroup(
                host: host,
                attachments: m.attachments.where((a) => !a.isVoice).toList(),
                gallery: _LazyGallery(app, conversation),
                width: media,
                mine: mine,
              ),
            ),
          ),
        if (hasText)
          Align(
            alignment: align,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxBubble),
              child: Semantics(
                container: true,
                explicitChildNodes: true,
                label: mine
                    ? ChatStrings.saidByMe(m.text)
                    : ChatStrings.saidByThem(m.text),
                child: _Bubble(
                  mine: mine,
                  position: entry.position,
                  child: _bubbleContent(
                    context,
                    m: m,
                    mine: mine,
                    meta: meta,
                    confirmLinks: host.confirmLinks,
                  ),
                ),
              ),
            ),
          ),
        if (!hasText && meta)
          Align(
            alignment: align,
            child: _Meta(
              message: m,
              conversation: conversation,
              onBubble: false,
            ),
          ),
        for (final p in m.previews)
          Align(
            alignment: align,
            child: Padding(
              padding: const EdgeInsets.only(
                top: YapSpace.xs,
                bottom: YapSpace.xxs,
              ),
              child: LinkCard(host: host, preview: p, width: media, copyOnLongPress: false),
            ),
          ),
        if (reactions.isNotEmpty)
          Align(
            alignment: align,
            child: Padding(
              padding: const EdgeInsets.only(top: YapSpace.xxs),
              child: Wrap(
                spacing: YapSpace.xs,
                runSpacing: YapSpace.xs,
                children: [
                  for (final e in reactions.entries)
                    _ReactionChip(
                      message: m,
                      emoji: e.key,
                      count: e.value,
                      mine:
                          app.username != null &&
                          m.reactions[app.username!] == e.key,
                    ),
                ],
              ),
            ),
          ),
        if (m.seq > 0) SeenBySummary(conversation: conversation, message: m),
      ],
    );
  }

  Widget _bubbleContent(
    BuildContext context, {
    required ChatMessage m,
    required bool mine,
    required bool meta,
    required bool confirmLinks,
  }) {
    final textAndMeta = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.end,
      spacing: 8,
      runSpacing: 2,
      children: [
        LinkText(
          m.text,
          confirmLinks: confirmLinks,
          onAccent: mine,
          selectable: false,
        ),
        if (meta)
          _Meta(
            message: m,
            conversation: conversation,
            onBubble: true,
          ),
      ],
    );
    if (m.rp == null) return textAndMeta;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _Quote(
          original: replyTo,
          mine: mine,
          onBubble: true,
          onTap: replyTo == null
              ? null
              : () => ChatActionsScope.maybeOf(context)?.scrollToSeq(replyTo!.seq),
        ),
        textAndMeta,
      ],
    );
  }
}

/// Safe local actions while an optimistic message is still sending (or has no confirmed seq yet).
List<YapMenuEntry> _pendingMessageMenu(
  BuildContext context,
  YapApp app,
  Conversation conversation,
  ChatMessage message,
) {
  final text = app.copyableText(message);
  return [
    if (text != null)
      YapMenuAction(
        label: MenuStrings.copyText,
        icon: Icons.copy,
        onTap: () {
          final messenger = context.mounted ? ScaffoldMessenger.maybeOf(context) : null;
          unawaited(
            Clipboard.setData(ClipboardData(text: text)).then((_) {
              final target = context.mounted
                  ? (ScaffoldMessenger.maybeOf(context) ?? messenger)
                  : messenger;
              if (target != null && target.mounted) {
                target.showSnackBar(const SnackBar(content: Text(ChatStrings.copied)));
              }
            }).catchError((Object _) {}),
          );
        },
      ),
    YapMenuAction(
      label: 'Cancel send',
      icon: Icons.close_rounded,
      destructive: true,
      onTap: () {
        unawaited(
          app
              .cancelPendingOrUndo(conversation.id, localId: message.localId)
              .catchError((Object _) {}),
        );
      },
    ),
  ];
}

/// A bubble that has not been sent yet, with Retry and optional Dismiss.
class FailedRow extends StatelessWidget {
  const FailedRow({
    super.key,
    required this.text,
    required this.onRetry,
    this.error,
    this.onDismiss,
  });

  final String text;
  final VoidCallback onRetry;
  final String? error;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final reason = (error != null && error!.trim().isNotEmpty)
        ? error!.trim()
        : ChatStrings.notSent;
    return Padding(
      padding: const EdgeInsets.only(top: YapSpace.md),
      child: Align(
        alignment: Alignment.centerRight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Opacity(
              opacity: 0.6,
              child: _Bubble(
                mine: true,
                position: BubblePosition.single,
                child: Text(
                  text,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: c.onBubbleMine,
                  ),
                ),
              ),
            ),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(Icons.error_outline, size: 16, color: c.danger),
                const SizedBox(width: YapSpace.xs),
                Text(
                  reason,
                  style: theme.textTheme.labelMedium?.copyWith(color: c.danger),
                ),
                TextButton(
                  onPressed: onRetry,
                  child: const Text(ChatStrings.retry),
                ),
                if (onDismiss != null)
                  IconButton(
                    onPressed: onDismiss,
                    tooltip: 'Dismiss',
                    icon: Icon(Icons.close, size: 18, color: c.textMuted),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// How a row comes in. A new bubble springs in; a bubble that replaces a typing preview fades in
/// over the same place; anything else is already there.
enum EnterMotion { none, spring, crossfade }

class _Enter extends StatefulWidget {
  const _Enter({required this.motion, required this.child});
  final EnterMotion motion;
  final Widget child;

  @override
  State<_Enter> createState() => _EnterState();
}

/// Plays once, when the row is first built. Rebuilding the row does not play it again.
class _EnterState extends State<_Enter> with SingleTickerProviderStateMixin {
  AnimationController? _c;
  CurvedAnimation? _curved;
  bool _started = false;
  bool _wrapFade = false;
  bool _spring = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _wrapFade = widget.motion != EnterMotion.none;
    final reduced = YapMotion.reduced(context);
    if (!_wrapFade || reduced) return;
    _spring = widget.motion == EnterMotion.spring;
    final c = AnimationController(
      vsync: this,
      duration: _spring
          ? const Duration(milliseconds: 160)
          : const Duration(milliseconds: 140),
    );
    _c = c;
    _curved = CurvedAnimation(
      parent: c,
      curve: _spring ? YapMotion.enter : Curves.easeOut,
    );
    c.forward(from: 0);
  }

  @override
  void dispose() {
    _curved?.dispose();
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curved = _curved;
    if (curved == null) {
      return _wrapFade
          ? FadeTransition(opacity: kAlwaysCompleteAnimation, child: widget.child)
          : widget.child;
    }
    final fade = FadeTransition(opacity: curved, child: widget.child);
    if (!_spring) return fade;
    return AnimatedBuilder(
      animation: curved,
      child: fade,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, (1 - curved.value) * 6),
        child: child,
      ),
    );
  }
}

/// Highlights a scrolled-to message without swapping widget tree depth (which would unmount
/// stateful children like [VideoCard] or [VoiceNote]) and without allocating an
/// [AnimationController] for rows that are never highlighted.
class _HighlightSurface extends StatefulWidget {
  const _HighlightSurface({required this.highlighted, required this.child});
  final bool highlighted;
  final Widget child;

  @override
  State<_HighlightSurface> createState() => _HighlightSurfaceState();
}

class _HighlightSurfaceState extends State<_HighlightSurface>
    with SingleTickerProviderStateMixin {
  AnimationController? _c;

  void _onTick() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_HighlightSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.highlighted == widget.highlighted) return;
    final duration = YapMotion.duration(context, YapMotion.medium);
    if (duration == Duration.zero) {
      _c?.value = widget.highlighted ? 1 : 0;
      return;
    }
    var c = _c;
    if (c == null) {
      c = AnimationController(
        vsync: this,
        duration: duration,
        value: oldWidget.highlighted ? 1 : 0,
      )..addListener(_onTick);
      _c = c;
    }
    c.duration = duration;
    if (widget.highlighted) {
      c.forward();
    } else {
      c.reverse();
    }
  }

  @override
  void dispose() {
    _c?.removeListener(_onTick);
    _c?.dispose();
    super.dispose();
  }

  BoxDecoration _decoration(BuildContext context, double t) => t <= 0
      ? const BoxDecoration()
      : BoxDecoration(
          borderRadius: BorderRadius.circular(YapRadius.bubble),
          color: context.yap.accent.withValues(alpha: 0.14 * t),
        );

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final t = c == null
        ? (widget.highlighted ? 1.0 : 0.0)
        : Curves.easeOut.transform(c.value);
    return DecoratedBox(
      decoration: _decoration(context, t),
      child: widget.child,
    );
  }
}

/// Defers the O(N) [chatGallery] scan until a media tile is actually tapped and the viewer
/// iterates the gallery, keeping [MessageRow.build] O(1).
class _LazyGallery extends ListBase<Attachment> {
  _LazyGallery(this._app, this._conversation);

  final YapApp _app;
  final Conversation _conversation;
  List<Attachment>? _cached;

  List<Attachment> get _items => _cached ??= chatGallery(_app, _conversation);

  @override
  Iterator<Attachment> get iterator => _items.iterator;

  @override
  int get length => _items.length;

  @override
  set length(int value) => throw UnsupportedError('Read-only gallery');

  @override
  Attachment operator [](int index) => _items[index];

  @override
  void operator []=(int index, Attachment value) =>
      throw UnsupportedError('Read-only gallery');
}

/// The bubble itself: the gradient for my messages, the quiet surface for theirs, corners from the
/// run.
class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.mine,
    required this.position,
    required this.child,
  });
  final bool mine;
  final BubblePosition position;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final lightTheirs = !mine && c.brightness == Brightness.light;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: mine ? c.bubbleGradient : null,
        color: mine ? null : c.bubbleTheirs,
        border: lightTheirs ? Border.all(color: c.divider, width: 1) : null,
        borderRadius: BubbleCluster.radii(mine: mine, position: position),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 8, 13, 8),
        child: child,
      ),
    );
  }
}

/// The message this one replies to, shown inside the bubble (or above media-only replies):
/// soft tinted rounded card with a reply icon, sender, and one line. Tap jumps to the original.
class _Quote extends StatelessWidget {
  const _Quote({
    required this.original,
    required this.mine,
    required this.onTap,
    this.onBubble = true,
  });
  final ChatMessage? original;
  final bool mine;
  final VoidCallback? onTap;
  final bool onBubble;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final onAccent = onBubble && mine;
    final ink = onAccent ? c.onBubbleMine : c.text;
    final fill = onAccent
        ? c.onBubbleMine.withValues(alpha: 0.14)
        : c.surfaceRaised;
    final borderColor = onAccent
        ? c.onBubbleMine.withValues(alpha: 0.22)
        : c.divider;
    final radius = BorderRadius.circular(YapRadius.sm);
    final o = original;
    if (o == null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: YapSpace.xs),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: YapSpace.sm,
            vertical: YapSpace.xs,
          ),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: radius,
            border: Border.all(color: borderColor, width: 0.75),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.reply_rounded,
                size: 13,
                color: onAccent
                    ? c.onBubbleMine.withValues(alpha: 0.8)
                    : c.textMuted,
              ),
              const SizedBox(width: YapSpace.xs),
              Flexible(
                child: Text(
                  ChatStrings.originalGone,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: onAccent
                        ? c.onBubbleMine.withValues(alpha: 0.8)
                        : c.textMuted,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final who = o.mine ? GroupStrings.you : o.sender;
    final whoColor = onAccent
        ? c.onBubbleMine
        : (o.mine ? c.accent : memberColorFor(c, who));
    return Semantics(
      button: onTap != null,
      label: '${ChatStrings.replyingTo(who)}: ${quoteLine(o)}',
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.only(bottom: YapSpace.xs),
          child: Material(
            color: fill,
            shape: RoundedRectangleBorder(
              borderRadius: radius,
              side: BorderSide(color: borderColor, width: 0.75),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              borderRadius: radius,
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: YapSpace.sm,
                    vertical: YapSpace.xs,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.reply_rounded,
                            size: 13,
                            color: whoColor,
                          ),
                          const SizedBox(width: YapSpace.xs),
                          Flexible(
                            child: Text(
                              who,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: whoColor,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Text(
                        quoteLine(o),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: ink.withValues(alpha: 0.85),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The small line at the bottom right of a bubble: "edited", the time and (for mine) the receipt.
class _Meta extends StatelessWidget {
  const _Meta({
    required this.message,
    required this.conversation,
    required this.onBubble,
  });
  final ChatMessage message;
  final Conversation conversation;
  final bool onBubble;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final ink = onBubble && message.mine ? c.onBubbleMine.withValues(alpha: 0.85) : c.textMuted;
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(
      color: ink,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Padding(
      padding: onBubble ? EdgeInsets.zero : const EdgeInsets.only(top: YapSpace.xxs),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.end,
        spacing: YapSpace.xs,
        children: [
          if (message.pinned)
            Semantics(
              container: true,
              label: PinStrings.pinned,
              child: ExcludeSemantics(
                child: Icon(Icons.push_pin_rounded, size: 13, color: ink),
              ),
            ),
          if (message.edited) Text(ChatStrings.edited, style: style),
          Text(shortTime(message.time), style: style),
          ReceiptTicks(
            conversation: conversation,
            message: message,
            onBubble: onBubble,
          ),
        ],
      ),
    );
  }
}

class _ReactionChip extends StatelessWidget {
  const _ReactionChip({
    required this.message,
    required this.emoji,
    required this.count,
    required this.mine,
  });
  final ChatMessage message;
  final String emoji;
  final int count;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final label = count > 1 ? '$emoji $count' : emoji;
    return Semantics(
      button: true,
      selected: mine,
      label: '$emoji, $count${mine ? ', yours' : ''}',
      onTap: () => ChatActionsScope.maybeOf(context)?.react(message, emoji),
      child: ExcludeSemantics(
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: () {
              final actions = ChatActionsScope.maybeOf(context);
              actions?.react(message, emoji);
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: YapSpace.tapTarget,
                minHeight: YapSpace.tapTarget,
              ),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: mine ? c.accentSoft : c.surfaceRaised,
                    borderRadius: BorderRadius.circular(YapRadius.pill),
                    border: Border.all(color: mine ? c.accent : c.divider),
                  ),
                  child: Text(
                    label,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
