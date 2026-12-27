// The chat's header: a frosted bar over the messages. Back (on phones), the avatar (ringed while
// they type), the name, one line of status, the call buttons and the chat menu.

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../../state/models.dart';
import '../call/call_buttons.dart';
import '../groups/group_chrome.dart';
import '../groups/group_info_screen.dart';
import '../settings/chat_settings_sheet.dart';
import '../strings/chat.dart';
import '../strings/groups.dart';
import '../theme/glass_bar.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import '../web_history.dart';
import 'timer_chip.dart';

class ChatHeader extends StatelessWidget {
  const ChatHeader({
    super.key,
    required this.app,
    required this.conversation,
    required this.embedded,
    this.typers,
  });

  final YapApp app;
  final Conversation conversation;

  /// In the wide two-pane layout there is no back button.
  final bool embedded;

  /// Optional explicit list of active typers; when omitted, live typers are read dynamically
  /// inside a scoped [YapApp.typingChanges] listener.
  final List<LiveDraft>? typers;

  List<LiveDraft> _activeTypers() {
    if (typers != null && typers!.isNotEmpty) return typers!;
    return [
      for (final t in conversation.typers.values)
        if (!app.blockedUsernames.contains(t.sender)) t,
    ];
  }

  /// The status line: typing indicator (accent), the member count in groups, or nothing.
  String? _status(List<LiveDraft> active) {
    final c = conversation;
    if (active.isNotEmpty) {
      final first = active.first;
      return c.isGroup
          ? GroupStrings.indicatorTyping(first.sender)
          : ChatStrings.typingNow;
    }
    if (c.isGroup) {
      return GroupStrings.membersCount(c.members.where((m) => m.active).length);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = conversation;
    final colors = context.yap;
    final theme = Theme.of(context);
    final timer = app.timerSecondsFor(c);

    final identity = RepaintBoundary(
      child: ListenableBuilder(
        listenable: app.typingChanges(c.id),
        builder: (context, _) {
          final active = _activeTypers();
          final typing = active.isNotEmpty;
          final status = _status(active);
          final title = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                c.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Row(
                children: [
                  if (status != null)
                    Flexible(
                      child: Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: typing ? colors.accent : colors.textMuted,
                          fontWeight: typing ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ),
                  if (timer > 0) ...[
                    if (status != null) const SizedBox(width: YapSpace.xs),
                    TimerChip(seconds: timer),
                  ],
                ],
              ),
            ],
          );
          return Row(
            children: [
              YapAvatar(
                name: c.isGroup ? c.title : c.peer,
                size: 36,
                live: typing,
                showPhoto: !c.isGroup,
              ),
              const SizedBox(width: YapSpace.sm),
              Expanded(child: title),
            ],
          );
        },
      ),
    );

    return GlassBar(
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            embedded ? YapSpace.lg : YapSpace.xs,
            YapSpace.xs,
            YapSpace.xs,
            YapSpace.xs,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: YapSpace.tapTarget),
            child: Row(
              children: [
                if (!embedded)
                  IconButton(
                    tooltip: ChatStrings.back,
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () {
                      FocusManager.instance.primaryFocus?.unfocus();
                      resetWebViewport();
                      Navigator.of(context).maybePop();
                    },
                  ),
                Expanded(
                  child: c.isGroup
                      ? Semantics(
                          button: true,
                          label: '${c.title}. ${GroupStrings.groupInfo}',
                          child: Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(YapRadius.md),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => GroupInfoScreen(
                                    app: app,
                                    conversationId: c.id,
                                    onOpenChatSettings: (ctx) =>
                                        showChatSettingsSheet(
                                          ctx,
                                          app,
                                          app.conversation(c.id) ?? c,
                                        ),
                                  ),
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: YapSpace.xxs,
                                ),
                                child: identity,
                              ),
                            ),
                          ),
                        )
                      : identity,
                ),
                CallHeaderActions(app: app, conversation: c),
                ChatMenuButton(
                  app: app,
                  conversation: c,
                  onDeleted: embedded
                      ? null
                      : () {
                          if (context.mounted) Navigator.of(context).maybePop();
                        },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
