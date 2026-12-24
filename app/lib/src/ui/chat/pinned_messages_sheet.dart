// Pinned messages: the slim bar under the chat header and the sheet that lists every pin.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../format.dart';
import '../strings/groups.dart';
import '../strings/menu.dart';
import '../strings/pins.dart';
import '../theme/theme.dart';
import '../theme/yap_sheet.dart';
import 'chat_controller.dart';

/// Height of the pinned-message bar that sits under the chat header.
const double kPinnedBarHeight = 44;

String _who(ChatMessage m) {
  if (m.mine) return GroupStrings.you;
  return m.sender.isEmpty ? GroupStrings.you : m.sender;
}

/// The slim bar under the header showing the newest pinned message. Tapping it jumps to the
/// message; with more than one pin a trailing count button opens the list of all pins.
class PinnedMessagesBar extends StatelessWidget {
  const PinnedMessagesBar({
    super.key,
    required this.app,
    required this.conversation,
    required this.messages,
  });

  final YapApp app;
  final Conversation conversation;

  /// Pinned messages, newest first (see [Conversation.pinnedMessages]).
  final List<ChatMessage> messages;

  Future<void> _openSheet(BuildContext context) async {
    final seq = await showPinnedMessages(context, app, conversation);
    if (seq != null && context.mounted) {
      ChatActionsScope.maybeOf(context)?.scrollToSeq(seq);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (messages.isEmpty) return const SizedBox.shrink();
    final c = context.yap;
    final theme = Theme.of(context);
    final top = messages.first;
    final sender = _who(top);
    final preview = top.summary;
    final count = messages.length;
    void jump() => ChatActionsScope.maybeOf(context)?.scrollToSeq(top.seq);
    final main = Semantics(
      container: true,
      button: true,
      label: PinStrings.barLabel(sender, preview),
      onTap: jump,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: jump,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm),
            child: Row(
              children: [
                Icon(Icons.push_pin_rounded, size: 16, color: c.accent),
                const SizedBox(width: YapSpace.xs),
                Flexible(
                  flex: 2,
                  child: Text(
                    sender,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: c.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: YapSpace.xs),
                Expanded(
                  flex: 5,
                  child: Text(
                    preview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: c.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return SizedBox(
      height: kPinnedBarHeight,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surfaceRaised,
          border: Border(bottom: BorderSide(color: c.divider)),
        ),
        child: Row(
          children: [
            Expanded(child: main),
            if (count > 1)
              Padding(
                padding: const EdgeInsets.only(right: YapSpace.xs),
                child: Semantics(
                  container: true,
                  button: true,
                  label: PinStrings.count(count),
                  hint: PinStrings.openPinned(count),
                  onTap: () => _openSheet(context),
                  excludeSemantics: true,
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      customBorder: const StadiumBorder(),
                      onTap: () => _openSheet(context),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: YapSpace.tapTarget,
                          minHeight: YapSpace.tapTarget,
                        ),
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: YapSpace.sm,
                              vertical: YapSpace.xxs,
                            ),
                            decoration: BoxDecoration(
                              color: c.accentSoft,
                              borderRadius: BorderRadius.circular(YapRadius.pill),
                              border: Border.all(
                                color: c.accent.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Text(
                              PinStrings.count(count),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: c.onAccentSoft,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Opens the sheet listing every pinned message. Completes with the sequence number of the row
/// the person picked, or null when the sheet is closed without a jump.
Future<int?> showPinnedMessages(
  BuildContext context,
  YapApp app,
  Conversation conversation,
) => YapSheet.show<int>(
  context,
  builder: (_) => _PinnedMessagesSheet(app: app, conversation: conversation),
);

class _PinnedMessagesSheet extends StatelessWidget {
  const _PinnedMessagesSheet({required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  Future<void> _unpin(BuildContext context, ChatMessage m) async {
    try {
      await app.setMessagePinned(conversation.id, m.seq, false);
    } on MessageActionException catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(error.message)),
        );
      }
      return;
    } on ApiException catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(error.message)),
        );
      }
      return;
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text(MenuStrings.actionFailed)),
        );
      }
      return;
    }
    if (context.mounted && app.pinnedMessages(conversation.id).isEmpty) {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final height = MediaQuery.sizeOf(context).height;
    return SizedBox(
      height: (height * 0.6).clamp(200, 560).toDouble(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              YapSpace.lg,
              YapSpace.md,
              YapSpace.lg,
              YapSpace.sm,
            ),
            child: Text(
              PinStrings.pinnedMessages,
              style: theme.textTheme.titleLarge,
            ),
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: app,
              builder: (context, _) {
                final pins = app.pinnedMessages(conversation.id);
                if (pins.isEmpty) {
                  return Center(
                    child: Text(
                      PinStrings.pinnedEmpty,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: context.yap.textMuted,
                      ),
                    ),
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.only(bottom: YapSpace.md),
                  itemCount: pins.length,
                  separatorBuilder: (context, _) => Divider(
                    height: 1,
                    color: context.yap.divider,
                  ),
                  itemBuilder: (context, i) {
                    final m = pins[i];
                    return _PinnedRow(
                      message: m,
                      onTap: () => Navigator.pop(context, m.seq),
                      onUnpin: () => _unpin(context, m),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _PinnedRow extends StatelessWidget {
  const _PinnedRow({
    required this.message,
    required this.onTap,
    required this.onUnpin,
  });
  final ChatMessage message;
  final VoidCallback onTap;
  final VoidCallback onUnpin;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final sender = _who(message);
    final preview = message.summary;
    final time = shortTime(message.time);
    return Row(
      children: [
        Expanded(
          child: Semantics(
            container: true,
            button: true,
            label: PinStrings.rowLabel(sender, preview, time),
            onTap: onTap,
            excludeSemantics: true,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    YapSpace.lg,
                    YapSpace.sm,
                    YapSpace.xs,
                    YapSpace.sm,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          Icons.push_pin_rounded,
                          size: 16,
                          color: c.accent,
                        ),
                      ),
                      const SizedBox(width: YapSpace.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    sender,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          color: c.text,
                                          fontWeight: FontWeight.w600,
                                        ),
                                  ),
                                ),
                                const SizedBox(width: YapSpace.xs),
                                Text(
                                  time,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: c.textMuted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: YapSpace.xxs),
                            Text(
                              preview,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: c.text,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: YapSpace.xs),
          child: IconButton(
            tooltip: PinStrings.unpin,
            onPressed: onUnpin,
            icon: Icon(Icons.push_pin_outlined, color: c.textMuted),
          ),
        ),
      ],
    );
  }
}
