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

String _who(ChatMessage m, Conversation conversation) {
  if (m.mine) return GroupStrings.you;
  if (m.sender.isNotEmpty) return m.sender;
  if (!conversation.isGroup && conversation.peer.isNotEmpty) {
    return conversation.peer;
  }
  return 'Someone';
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
    final sender = _who(top, conversation);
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
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: count > 1 ? YapSpace.tapTarget : kPinnedBarHeight,
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                YapSpace.lg,
                YapSpace.xs + 2,
                count > 1 ? YapSpace.xs : YapSpace.lg,
                YapSpace.xs + 2,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: c.accentSoft,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.push_pin_rounded,
                      size: 15,
                      color: c.accent,
                    ),
                  ),
                  const SizedBox(width: YapSpace.sm + 2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          sender,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: c.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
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
    );

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kPinnedBarHeight),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface,
          border: Border(bottom: BorderSide(color: c.divider, width: 0.5)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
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
                              borderRadius: BorderRadius.circular(
                                YapRadius.pill,
                              ),
                            ),
                            child: Text(
                              PinStrings.count(count),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: c.onAccentSoft,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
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

class _PinnedMessagesSheet extends StatefulWidget {
  const _PinnedMessagesSheet({required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  @override
  State<_PinnedMessagesSheet> createState() => _PinnedMessagesSheetState();
}

class _PinnedMessagesSheetState extends State<_PinnedMessagesSheet> {
  String? _error;
  late Listenable _listenable;

  Listenable _createListenable() => Listenable.merge([
        widget.app.messagesChanges(widget.conversation.id),
        widget.app.rootChanges,
      ]);

  @override
  void initState() {
    super.initState();
    _listenable = _createListenable();
  }

  @override
  void didUpdateWidget(_PinnedMessagesSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app ||
        oldWidget.conversation.id != widget.conversation.id) {
      _listenable = _createListenable();
    }
  }

  Future<void> _unpin(ChatMessage m) async {
    try {
      await widget.app.setMessagePinned(widget.conversation.id, m.seq, false);
    } on MessageActionException catch (error) {
      if (mounted) setState(() => _error = error.message);
      return;
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
      return;
    } catch (_) {
      if (mounted) setState(() => _error = MenuStrings.actionFailed);
      return;
    }
    if (!mounted) return;
    setState(() => _error = null);
    if (widget.app.pinnedMessages(widget.conversation.id).isEmpty) {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final conversation = widget.conversation;
    final theme = Theme.of(context);
    final viewportHeight = MediaQuery.sizeOf(context).height;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final topInset = MediaQuery.paddingOf(context).top;
    final maxSheet = (viewportHeight - keyboard - topInset - 48)
        .clamp(160.0, 560.0)
        .toDouble();
    final sheetHeight = (viewportHeight * 0.6).clamp(160.0, maxSheet).toDouble();
    return SizedBox(
      height: sheetHeight,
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
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                YapSpace.lg,
                0,
                YapSpace.lg,
                YapSpace.sm,
              ),
              child: Semantics(
                liveRegion: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.error_outline,
                      size: 18,
                      color: context.yap.danger,
                    ),
                    const SizedBox(width: YapSpace.xs),
                    Expanded(
                      child: Text(
                        _error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: context.yap.danger,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: ListenableBuilder(
              listenable: _listenable,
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
                      conversation: conversation,
                      message: m,
                      onTap: () => Navigator.pop(context, m.seq),
                      onUnpin: () => _unpin(m),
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
    required this.conversation,
    required this.message,
    required this.onTap,
    required this.onUnpin,
  });
  final Conversation conversation;
  final ChatMessage message;
  final VoidCallback onTap;
  final VoidCallback onUnpin;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final sender = _who(message, conversation);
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
            tooltip: PinStrings.unpinFrom(sender, preview),
            onPressed: onUnpin,
            icon: Icon(Icons.push_pin_outlined, color: c.textMuted),
          ),
        ),
      ],
    );
  }
}
