// One message in the chat: its bubble (grouped with its run), the quote of the message it replies
// to, reactions, the time and receipt at the bottom right, and the lines for deleted and unsent
// messages. Photos, files and link cards come from ui/media and attachments.dart.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../attachments.dart';
import '../format.dart';
import '../media/layout.dart';
import '../media/links.dart';
import '../receipts/receipt_ticks.dart';
import '../receipts/seen_by.dart';
import '../strings/chat.dart';
import '../strings/groups.dart';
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
      entries: messageMenu(context, app, conversation, m),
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
      child: _Enter(
        motion: animate,
        child: AnimatedContainer(
          duration: YapMotion.duration(context, YapMotion.medium),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(YapRadius.bubble),
            color: highlighted
                ? c.accent.withValues(alpha: 0.14)
                : const Color(0x00000000),
          ),
          child: row,
        ),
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
                gallery: chatGallery(app, conversation),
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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (m.rp != null)
                        _Quote(
                          original: replyTo,
                          mine: mine,
                          onTap: replyTo == null
                              ? null
                              : () =>
                                    ChatActionsScope.maybeOf(context)
                                        ?.scrollToSeq(replyTo!.seq),
                        ),
                      LinkText(
                        m.text,
                        confirmLinks: host.confirmLinks,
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
                  ),
                ),
              ),
            ),
          ),
        if (!hasText && meta && (mine || m.edited || m.pinned))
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
        SeenBySummary(conversation: conversation, message: m),
      ],
    );
  }
}

/// A bubble that has not been sent yet, with Retry. It stays on this screen only.
class FailedRow extends StatelessWidget {
  const FailedRow({super.key, required this.text, required this.onRetry});

  final String text;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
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
                  ChatStrings.notSent,
                  style: theme.textTheme.labelMedium?.copyWith(color: c.danger),
                ),
                TextButton(
                  onPressed: onRetry,
                  child: const Text(ChatStrings.retry),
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
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: YapMotion.letter,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final spring = widget.motion == EnterMotion.spring;
    final reduced = YapMotion.reduced(context);
    _c.duration = spring ? YapMotion.letter : const Duration(milliseconds: 140);
    if (widget.motion == EnterMotion.none || reduced) {
      _c.value = 1;
    } else {
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spring = widget.motion == EnterMotion.spring;
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        final t = spring
            ? Curves.easeOutBack.transform(_c.value)
            : Curves.easeOut.transform(_c.value);
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, spring ? (1 - t) * 8 : 0),
            child: child,
          ),
        );
      },
    );
  }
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
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: mine ? c.bubbleGradient : null,
        color: mine ? null : c.bubbleTheirs,
        borderRadius: BubbleCluster.radii(mine: mine, position: position),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
        child: child,
      ),
    );
  }
}

/// The message this one replies to, shown inside the bubble: sender, one line, an accent bar. Tap
/// jumps to the original.
class _Quote extends StatelessWidget {
  const _Quote({
    required this.original,
    required this.mine,
    required this.onTap,
  });
  final ChatMessage? original;
  final bool mine;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final ink = mine ? c.onBubbleMine : c.text;
    final o = original;
    if (o == null) {
      return Container(
        margin: const EdgeInsets.only(bottom: YapSpace.xs),
        padding: const EdgeInsets.only(left: YapSpace.sm),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: ink.withValues(alpha: 0.5), width: 3),
          ),
        ),
        child: Text(
          ChatStrings.originalGone,
          style: theme.textTheme.bodySmall?.copyWith(
            color: mine ? c.onBubbleMine.withValues(alpha: 0.8) : c.textMuted,
            fontStyle: FontStyle.italic,
          ),
        ),
      );
    }
    final who = o.mine ? GroupStrings.you : o.sender;
    final bar = mine ? c.onBubbleMine : c.accent;
    return Semantics(
      button: onTap != null,
      label: '${ChatStrings.replyingTo(who)}: ${quoteLine(o)}',
      child: ExcludeSemantics(
        child: InkWell(
          borderRadius: BorderRadius.circular(YapRadius.xs),
          onTap: onTap,
          child: Container(
            margin: const EdgeInsets.only(bottom: YapSpace.xs),
            padding: const EdgeInsets.fromLTRB(
              YapSpace.sm,
              YapSpace.xxs,
              YapSpace.xs,
              YapSpace.xxs,
            ),
            decoration: BoxDecoration(
              color: mine
                  ? c.onBubbleMine.withValues(alpha: 0.14)
                  : c.surface.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(YapRadius.xs),
              border: Border(left: BorderSide(color: bar, width: 3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  who,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: mine
                        ? c.onBubbleMine
                        : (o.mine ? c.accent : memberColorFor(c, who)),
                    fontWeight: FontWeight.w600,
                  ),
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
      padding: const EdgeInsets.only(top: YapSpace.xxs),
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
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () {
            final actions = ChatActionsScope.maybeOf(context);
            actions?.react(message, emoji);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: mine ? c.accentSoft : c.surfaceRaised,
              borderRadius: BorderRadius.circular(YapRadius.pill),
              border: Border.all(color: mine ? c.accent : c.divider),
            ),
            child: Text(label, style: Theme.of(context).textTheme.labelMedium),
          ),
        ),
      ),
    );
  }
}
