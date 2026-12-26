// In-app moderation report sheet. End-to-end encrypted chats never expose message contents to the
// server automatically; the person chooses a reason and opts in to sharing a message excerpt.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../auth_layout.dart';
import '../strings/moderation.dart';
import '../theme/haptics.dart';
import '../theme/theme.dart';
import '../theme/yap_sheet.dart';

/// Opens the moderation report sheet as a bottom sheet on phones or a centred panel on wide screens.
Future<void> showReportSheet(
  BuildContext context,
  YapApp app, {
  String? targetUsername,
  String? conversationId,
  int? messageSeq,
  String? messagePreview,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return YapSheet.show<void>(
    context,
    builder: (sheetContext) => _ReportSheet(
      app: app,
      messenger: messenger,
      targetUsername: targetUsername,
      conversationId: conversationId,
      messageSeq: messageSeq,
      messagePreview: messagePreview,
    ),
  );
}

class _ReportSheet extends StatefulWidget {
  const _ReportSheet({
    required this.app,
    required this.messenger,
    this.targetUsername,
    this.conversationId,
    this.messageSeq,
    this.messagePreview,
  });

  final YapApp app;
  final ScaffoldMessengerState? messenger;
  final String? targetUsername;
  final String? conversationId;
  final int? messageSeq;
  final String? messagePreview;

  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  final _details = TextEditingController();
  String? _reason;
  String? _error;
  bool _includeExcerpt = true;
  bool _alsoBlock = true;
  bool _busy = false;

  String? get _target {
    final raw = widget.targetUsername?.trim();
    if (raw == null || raw.isEmpty) return null;
    return raw;
  }

  String? get _preview {
    final raw = widget.messagePreview?.trim();
    if (raw == null || raw.isEmpty) return null;
    return raw;
  }

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final reason = _reason;
    if (reason == null || _busy) return;
    final messenger = ScaffoldMessenger.maybeOf(context) ?? widget.messenger;
    final target = _target;
    final preview = _preview;
    final detailsText = _details.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.app.reportContent(
        reason: reason,
        targetUsername: target,
        conversationId: widget.conversationId,
        messageSeq: widget.messageSeq,
        details: detailsText.isEmpty ? null : detailsText,
        excerpt: preview != null && _includeExcerpt ? preview : null,
      );
      var blockFailed = false;
      if (_alsoBlock && target != null) {
        try {
          await widget.app.blockUser(target);
        } catch (_) {
          blockFailed = true;
        }
      }
      if (mounted) Navigator.of(context).pop();
      if (messenger != null && messenger.mounted) {
        messenger
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(
                blockFailed
                    ? ModerationStrings.reportSentBlockFailed(target!)
                    : ModerationStrings.reportSent,
              ),
            ),
          );
      }
    } on ApiException catch (e) {
      final text = e.message.trim().isEmpty ? ModerationStrings.reportFailed : e.message;
      if (mounted) setState(() => _error = text);
    } catch (_) {
      if (mounted) setState(() => _error = ModerationStrings.reportFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final target = _target;
    final preview = _preview;
    final isWide = YapSheet.isWide(context);

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            target != null ? ModerationStrings.sheetTitleFor(target) : ModerationStrings.sheetTitle,
            style: theme.textTheme.titleLarge,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(height: YapSpace.sm),
        Text(
          preview != null
              ? ModerationStrings.explanationWithMessage
              : ModerationStrings.explanationGeneral,
          style: theme.textTheme.bodySmall?.copyWith(color: c.textMuted),
        ),
        const SizedBox(height: YapSpace.lg),
        Semantics(
          header: true,
          child: Text(
            ModerationStrings.reasonHeading,
            style: theme.textTheme.titleSmall,
          ),
        ),
        const SizedBox(height: YapSpace.sm),
        Wrap(
          spacing: YapSpace.xs,
          runSpacing: YapSpace.xs,
          children: [
            for (final option in ModerationStrings.reasons)
              _ReasonPill(
                label: option.label,
                selected: _reason == option.code,
                enabled: !_busy,
                onTap: () {
                  Haptics.select();
                  setState(() {
                    _reason = option.code;
                    _error = null;
                  });
                },
              ),
          ],
        ),
        if (preview != null) ...[
          const SizedBox(height: YapSpace.md),
          DecoratedBox(
            decoration: BoxDecoration(
              color: c.surfaceRaised,
              borderRadius: BorderRadius.circular(YapRadius.md),
              border: Border.all(color: c.divider),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: YapSpace.md,
                vertical: YapSpace.sm,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(
                      Icons.format_quote_rounded,
                      size: 18,
                      color: c.accent,
                    ),
                  ),
                  const SizedBox(width: YapSpace.sm),
                  Expanded(
                    child: Text(
                      preview,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(color: c.text),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: YapSpace.xs),
          CheckboxListTile(
            value: _includeExcerpt,
            onChanged: _busy ? null : (v) => setState(() => _includeExcerpt = v ?? true),
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            title: Text(
              ModerationStrings.includeMessage,
              style: theme.textTheme.bodyMedium?.copyWith(color: c.text),
            ),
          ),
        ],
        const SizedBox(height: YapSpace.md),
        Text(
          ModerationStrings.detailsLabel,
          style: theme.textTheme.titleSmall,
        ),
        const SizedBox(height: YapSpace.xs),
        TextField(
          controller: _details,
          enabled: !_busy,
          maxLength: 2000,
          minLines: 2,
          maxLines: 4,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            hintText: ModerationStrings.detailsHint,
            helperText: ModerationStrings.detailsHelper,
          ),
        ),
        if (target != null) ...[
          const SizedBox(height: YapSpace.xs),
          CheckboxListTile(
            value: _alsoBlock,
            onChanged: _busy ? null : (v) => setState(() => _alsoBlock = v ?? true),
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            title: Text(
              ModerationStrings.alsoBlock(target),
              style: theme.textTheme.bodyMedium?.copyWith(color: c.text),
            ),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: YapSpace.md),
          InlineError(message: _error!),
        ],
        const SizedBox(height: YapSpace.lg),
        FilledButton(
          onPressed: _reason == null || _busy ? null : _submit,
          child: _busy
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: c.onAccent,
                      ),
                    ),
                    const SizedBox(width: YapSpace.sm),
                    const Text(ModerationStrings.submittingAction),
                  ],
                )
              : const Text(ModerationStrings.submitAction),
        ),
        const SizedBox(height: YapSpace.xs),
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text(ModerationStrings.cancelAction),
        ),
      ],
    );

    // Wide YapSheet already provides a SingleChildScrollView + xl padding.
    if (isWide) return content;

    final maxHeight = MediaQuery.sizeOf(context).height * 0.88;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          YapSpace.lg,
          YapSpace.sm,
          YapSpace.lg,
          YapSpace.lg,
        ),
        child: content,
      ),
    );
  }
}

class _ReasonPill extends StatelessWidget {
  const _ReasonPill({
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final fill = selected ? c.accentSoft : c.surface;
    final border = selected ? c.accent : c.divider;
    final textColor = selected ? c.onAccentSoft : c.text;
    final iconColor = selected ? c.onAccentSoft : c.textMuted;

    return Semantics(
      inMutuallyExclusiveGroup: true,
      selected: selected,
      button: true,
      enabled: enabled,
      child: Material(
        color: fill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(YapRadius.pill),
          side: BorderSide(color: border, width: selected ? 1.5 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: YapSpace.tapTarget),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: YapSpace.md,
                vertical: YapSpace.xs,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ExcludeSemantics(
                    child: Icon(
                      selected ? Icons.check_circle : Icons.radio_button_unchecked,
                      size: 18,
                      color: iconColor,
                    ),
                  ),
                  const SizedBox(width: YapSpace.xs),
                  Flexible(
                    child: Text(
                      label,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: textColor,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
