// The strips and placeholders around the messages: a request to answer, a chat that is read-only
// here, a declined request, the loading skeleton and the empty chat.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/models.dart';
import '../chat_screen.dart';
import '../moderation/report_sheet.dart';
import '../shell_nav.dart';
import '../strings/chat.dart';
import '../strings/moderation.dart';
import '../theme/skeleton.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';

/// Shell of a banner above the composer: a surface card with a hairline edge.
class _Strip extends StatelessWidget {
  const _Strip({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(
        YapSpace.md,
        YapSpace.xs,
        YapSpace.md,
        0,
      ),
      padding: const EdgeInsets.all(YapSpace.md),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(YapRadius.md),
        border: Border.all(color: c.divider),
      ),
      child: child,
    );
  }
}

/// Someone wants to chat: accept, decline, or block them.
class RequestBar extends StatelessWidget {
  const RequestBar({super.key, required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await action();
    } on ApiException catch (e) {
      final target = context.mounted ? (ScaffoldMessenger.maybeOf(context) ?? messenger) : messenger;
      if (target != null && target.mounted) {
        target.showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _confirmBlock(BuildContext context) async {
    final peer = conversation.peer;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(ChatStrings.blockTitle(peer)),
        content: const Text(ChatStrings.blockBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text(ChatStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text(ChatStrings.block),
          ),
        ],
      ),
    );
    if (yes != true || !context.mounted) return;
    await _run(context, () => app.block(peer));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _Strip(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            ChatStrings.requestSummary(conversation.peer),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: YapSpace.xxs),
          Text(
            ChatStrings.requestHelp,
            style: theme.textTheme.bodySmall?.copyWith(
              color: context.yap.textMuted,
            ),
          ),
          const SizedBox(height: YapSpace.sm),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: YapSpace.xs,
            runSpacing: YapSpace.xs,
            children: [
              TextButton(
                onPressed: () => _run(context, () => app.decline(conversation)),
                child: const Text(ChatStrings.decline),
              ),
              TextButton.icon(
                icon: const Icon(Icons.flag_outlined, size: 18),
                label: const Text(ModerationStrings.reportAction),
                onPressed: () => showReportSheet(
                  context,
                  app,
                  targetUsername: conversation.peer,
                  conversationId: conversation.id,
                ),
              ),
              TextButton(
                onPressed: () => _confirmBlock(context),
                child: const Text(ChatStrings.block),
              ),
              FilledButton(
                onPressed: () => _run(context, () => app.accept(conversation)),
                child: const Text(ChatStrings.accept),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// This device is not part of the chat's encryption any more (the account's keys were reset).
class StaleBar extends StatelessWidget {
  const StaleBar({super.key, required this.app, required this.conversation});
  final YapApp app;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    return _Strip(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(ChatStrings.staleBanner(conversation.peer)),
          const SizedBox(height: YapSpace.sm),
          Wrap(
            alignment: WrapAlignment.end,
            children: [
              FilledButton(
                onPressed: () async {
                  final messenger = ScaffoldMessenger.maybeOf(context);
                  try {
                    final newId = await app.startConversation(conversation.peer);
                    if (!context.mounted) return;
                    if (!openConversationInShell(app, newId)) {
                      final nav = Navigator.of(context);
                      final route = MaterialPageRoute<void>(
                        builder: (_) => ChatScreen(app: app, conversationId: newId),
                      );
                      if (nav.canPop()) {
                        nav.pushReplacement(route);
                      } else {
                        nav.push(route);
                      }
                    }
                  } on ApiException catch (e) {
                    final target = context.mounted ? (ScaffoldMessenger.maybeOf(context) ?? messenger) : messenger;
                    if (target != null && target.mounted) {
                      target.showSnackBar(SnackBar(content: Text(e.message)));
                    }
                  }
                },
                child: const Text(ChatStrings.startNewChat),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A plain line for a request this person declined, or a read-only chat.
class NoticeBar extends StatelessWidget {
  const NoticeBar({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => _Strip(
        child: Semantics(
          liveRegion: true,
          child: Text(text),
        ),
      );
}

/// Placeholder rows while the history comes in.
class ChatSkeleton extends StatelessWidget {
  const ChatSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    const widths = [220.0, 160.0, 280.0, 200.0];
    return Padding(
      padding: const EdgeInsets.all(YapSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < widths.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: YapSpace.md),
              child: Align(
                alignment: i.isEven
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                child: YapSkeleton(
                  width: widths[i],
                  height: 44,
                  radius: BorderRadius.circular(YapRadius.bubble),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A chat with no messages yet.
class EmptyChat extends StatelessWidget {
  const EmptyChat({super.key, this.group = false});
  final bool group;

  @override
  Widget build(BuildContext context) => YapEmptyState(
    scene: YapScene.quiet,
    title: group ? ChatStrings.emptyGroupChat : ChatStrings.emptyChat,
    message: '',
  );
}
