// The "New message" sheet: a To: field of chips, suggestions, a thread preview and a composer.
// Nothing is created until the first message is sent. On a phone it is a full-height sheet; on
// wide screens a centred 560 px panel.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../strings/new_message.dart';
import '../theme/theme.dart';
import '../theme/glow_send_button.dart';
import '../theme/widgets.dart';
import 'new_message_model.dart';

/// Width from which the sheet is a centred panel.
const double _panelWidth = 560;
const double _wideBreakpoint = 600;

/// Opens the sheet. Completes with the id of the conversation that was sent into, or null when
/// the sheet was closed without sending. Closing it creates nothing.
Future<String?> showNewMessageSheet(
  BuildContext context,
  NewMessageActions actions, {String? initialUsername}
) {
  final size = MediaQuery.sizeOf(context);
  if (size.width >= _wideBreakpoint) {
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: context.yap.surface,
        insetPadding: const EdgeInsets.all(YapSpace.xl),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(YapRadius.sheet),
        ),
        child: SizedBox(
          width: _panelWidth,
          height: size.height * 0.84 > 720 ? 720 : size.height * 0.84,
          child: _NewMessageSheet(actions: actions, initialUsername: initialUsername),
        ),
      ),
    );
  }
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.yap.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(YapRadius.sheet),
      ),
    ),
    builder: (sheetContext) {
      final media = MediaQuery.of(sheetContext);
      return SizedBox(
        height: media.size.height - media.padding.top - YapSpace.sm,
        child: _NewMessageSheet(actions: actions, initialUsername: initialUsername),
      );
    },
  );
}

class _NewMessageSheet extends StatefulWidget {
  const _NewMessageSheet({required this.actions, this.initialUsername});
  final String? initialUsername;
  final NewMessageActions actions;

  @override
  State<_NewMessageSheet> createState() => _NewMessageSheetState();
}

class _NewMessageSheetState extends State<_NewMessageSheet> {
  /// A zero-width character kept in the To: field while it is empty, so Backspace in an empty field
  /// still reaches [TextField.onChanged] (and removes the last chip) on hardware and soft keyboards.
  static const _sentinel = '​';
  static const _suggestionLimit = 8;

  late final NewMessageModel model = NewMessageModel(widget.actions)
    ..addListener(_changed);
  final _to = TextEditingController(text: _sentinel);
  final _toFocus = FocusNode();
  final _groupName = TextEditingController();
  final _body = TextEditingController();
  final _bodyFocus = FocusNode();
  String _previousTo = _sentinel;
  String _typingToken = '';

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    final initial = widget.initialUsername;
    if (initial != null) {
      _setTo(initial);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _commitToken(initial);
      });
    }
  }

  bool _onHardwareKey(KeyEvent event) {
    if (!mounted || !_bodyFocus.hasFocus || event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.enter) return false;
    if (HardwareKeyboard.instance.isShiftPressed) return false;
    _send();
    return true;
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    model.removeListener(_changed);
    model.dispose();
    _to.dispose();
    _toFocus.dispose();
    _groupName.dispose();
    _body.dispose();
    _bodyFocus.dispose();
    super.dispose();
  }

  String get _visibleTo => _to.text.replaceAll(_sentinel, '');

  void _setTo(String text) {
    final value = text.isEmpty ? _sentinel : text;
    _to.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    _previousTo = value;
  }

  void _onToChanged(String value) {
    final previous = _previousTo;
    _previousTo = value;
    if (previous == _sentinel && value.isEmpty) {
      // Backspace in an empty field.
      model.removeLast();
      _setTo('');
      return;
    }
    final visible = value.replaceAll(_sentinel, '');
    final separator = RegExp(r'[,\s]').firstMatch(visible);
    if (separator != null) {
      final token = visible.substring(0, separator.start);
      final rest = visible.substring(separator.end);
      _setTo(rest);
      if (token.isNotEmpty) _commitToken(token);
      return;
    }
    if (visible.isEmpty) _setTo('');
    setState(() {});
  }

  /// Adds [raw] as a chip. Returns true when it was added (or was already there).
  Future<bool> _commitToken(String raw) async {
    final token = raw.trim();
    if (token.isEmpty) return false;
    _typingToken = token;
    final ok = await model.addTyped(token);
    if (!mounted) return ok;
    // Keep what the person typed on a failure, unless they have typed something new since.
    final typedNow = _visibleTo;
    if (ok && (typedNow.isEmpty || typedNow == token)) {
      _setTo('');
    } else if (!ok && typedNow.isEmpty) {
      _setTo(token);
    }
    return ok;
  }

  void _onToSubmitted(String value) {
    final visible = _visibleTo.trim();
    if (visible.isNotEmpty) {
      _commitToken(visible);
    } else if (model.people.isNotEmpty) {
      _bodyFocus.requestFocus();
    }
  }

  void _addSuggestion(String name) {
    model.addSuggestion(name);
    _toFocus.requestFocus();
  }

  Future<void> _send() async {
    final text = _body.text;
    final pending = _visibleTo.trim();
    if (pending.isNotEmpty && !model.locked) {
      final ok = await _commitToken(pending);
      if (!ok || !mounted) return;
    }
    if (!model.canSend(text)) return;
    try {
      final id = await model.send(text, title: _groupName.text.trim());
      if (!mounted) return;
      Navigator.of(context).pop(id);
    } catch (e) {
      if (!mounted) return;
      model.showError(
        e is ApiException ? e.message : NewMessageStrings.sendFailed,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final viewBottom = MediaQuery.viewInsetsOf(context).bottom;
    final people = model.people;
    final isGroup = model.isGroup;
    final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.6;
    final locked = model.locked;
    final visible = _visibleTo.trim();
    final suggestions = suggestionsFor(
      chats: model.actions.chats,
      me: model.actions.me,
      isBlocked: model.actions.isBlocked,
      exclude: model.names.toSet(),
      limit: _suggestionLimit,
    );
    final composerLabel = isGroup
        ? NewMessageStrings.messageGroup
        : people.isEmpty
        ? NewMessageStrings.messageGeneric
        : NewMessageStrings.messageTo(people.first.name);

    final body = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Padding(
        padding: EdgeInsets.only(bottom: viewBottom),
        child: Column(
          children: [
            _Header(
              title: isGroup
                  ? NewMessageStrings.groupTitle
                  : NewMessageStrings.title,
              subtitle: people.isEmpty
                  ? NewMessageStrings.subtitleEmpty
                  : isGroup
                  ? NewMessageStrings.subtitleGroup
                  : NewMessageStrings.subtitleDirect,
              onCancel: () => Navigator.of(context).pop(),
            ),
            Flexible(
              fit: largeText ? FlexFit.tight : FlexFit.loose,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  YapSpace.lg,
                  0,
                  YapSpace.lg,
                  YapSpace.sm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _ToField(
                      chips: [
                        for (final p in people)
                          _ChipData(
                            name: p.name,
                            refused: isGroup && p.groupCheck != GroupCheck.ok,
                          ),
                      ],
                      controller: _to,
                      focusNode: _toFocus,
                      enabled: !locked,
                      onChanged: _onToChanged,
                      onSubmitted: _onToSubmitted,
                      onRemove: (name) => model.remove(name),
                    ),
                    if (visible.isNotEmpty || model.checkingInput)
                      _AddRow(
                        name: visible.isEmpty ? _typingToken : visible,
                        checking: model.checkingInput,
                        onTap: () => _commitToken(visible),
                      ),
                    if (isGroup)
                      for (final p in people)
                        if (p.groupCheck != GroupCheck.ok)
                          Padding(
                            padding: const EdgeInsets.only(top: YapSpace.xs),
                            child: Text(
                              '${p.name}: ${p.groupCheck == GroupCheck.refused ? NewMessageStrings.refusedInGroup : NewMessageStrings.unknownInGroup}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: c.danger,
                              ),
                            ),
                          ),
                    if (isGroup)
                      Padding(
                        padding: const EdgeInsets.only(top: YapSpace.xs),
                        child: Text(
                          NewMessageStrings.count(
                            people.length + 1,
                            maxGroupPeople,
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: c.textMuted,
                          ),
                        ),
                      ),
                    if (people.length == 1 && !locked) ...[
                      const SizedBox(height: YapSpace.xs),
                      Text(
                        NewMessageStrings.requestNote,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: c.textMuted,
                        ),
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: () => _toFocus.requestFocus(),
                          child: const Text(NewMessageStrings.addMoreHint),
                        ),
                      ),
                    ],
                    if (model.notice != null)
                      Semantics(
                        liveRegion: true,
                        child: Padding(
                          padding: const EdgeInsets.only(top: YapSpace.xs),
                          child: Text(
                            model.notice!,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: model.noticeIsError
                                  ? c.danger
                                  : c.textMuted,
                            ),
                          ),
                        ),
                      ),
                    if (!locked && !suggestions.isEmpty)
                      _Suggestions(
                        recent: suggestions.recent,
                        fromGroups: suggestions.fromGroups,
                        onPick: _addSuggestion,
                      ),
                    if (isGroup && !locked) ...[
                      const SizedBox(height: YapSpace.sm),
                      TextField(
                        controller: _groupName,
                        enabled: !locked,
                        textCapitalization: TextCapitalization.sentences,
                        maxLength: 64,
                        decoration: const InputDecoration(
                          labelText: NewMessageStrings.groupName,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (!largeText) Expanded(
              child: Center(
                child: YapEmptyState(
                  scene: YapScene.quiet,
                  title: NewMessageStrings.emptyTitle,
                  message: NewMessageStrings.emptyMessage,
                ),
              ),
            ),
            _Composer(
              controller: _body,
              focusNode: _bodyFocus,
              label: composerLabel,
              canSend: model.canSend(_body.text),
              onChanged: (_) => setState(() {}),
              onSend: _send,
            ),
          ],
        ),
      ),
    );

    return _SpringIn(
      child: Material(
        color: c.surface,
        child: SafeArea(top: false, child: body),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.subtitle,
    required this.onCancel,
  });
  final String title;
  final String subtitle;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: YapSpace.sm),
          child: Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: c.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm),
          child: Row(
            children: [
              TextButton(
                onPressed: onCancel,
                child: const Text(NewMessageStrings.cancel),
              ),
              Expanded(
                child: Column(
                  children: [
                    Semantics(
                      header: true,
                      child: Text(title, style: theme.textTheme.titleMedium),
                    ),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: c.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              // Balances the Cancel button so the title stays centred.
              const SizedBox(width: 84),
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class _ChipData {
  const _ChipData({required this.name, required this.refused});
  final String name;
  final bool refused;
}

/// The To: row: "To:", the chips, and the field where the next name is typed.
class _ToField extends StatelessWidget {
  const _ToField({
    required this.chips,
    required this.controller,
    required this.focusNode,
    required this.enabled,
    required this.onChanged,
    required this.onSubmitted,
    required this.onRemove,
  });

  final List<_ChipData> chips;
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    return Padding(
      padding: const EdgeInsets.only(top: YapSpace.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              NewMessageStrings.toPrefix,
              style: theme.textTheme.bodyLarge?.copyWith(color: c.textMuted),
            ),
          ),
          const SizedBox(width: YapSpace.sm),
          Expanded(
            child: Wrap(
              spacing: YapSpace.xs,
              runSpacing: YapSpace.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final chip in chips)
                  InputChip(
                    key: ValueKey('chip-${chip.name}'),
                    avatar: chip.refused
                        ? Icon(Icons.error_outline, size: 18, color: c.danger)
                        : YapAvatar(name: chip.name, size: 22),
                    label: Text(chip.name),
                    deleteButtonTooltipMessage: NewMessageStrings.removeChip(
                      chip.name,
                    ),
                    onDeleted: enabled ? () => onRemove(chip.name) : null,
                  ),
                SizedBox(
                  key: const ValueKey('to-field'),
                  width: 170,
                  // The field always holds a hidden character (see the sheet's sentinel), so a
                  // decoration label would never show and screen readers would find no name. The
                  // name is set here, and the visible prompt is drawn under the field.
                  child: Semantics(
                    label: NewMessageStrings.toLabel,
                    child: Stack(
                      alignment: AlignmentDirectional.centerStart,
                      children: [
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: controller,
                          builder: (context, value, _) {
                            final empty = value.text
                                .replaceAll('\u200b', '')
                                .isEmpty;
                            if (!empty || chips.isNotEmpty) {
                              return const SizedBox.shrink();
                            }
                            return IgnorePointer(
                              child: ExcludeSemantics(
                                child: Text(
                                  NewMessageStrings.toLabel,
                                  style: theme.textTheme.bodyLarge?.copyWith(
                                    color: c.textMuted,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                        TextField(
                          controller: controller,
                          focusNode: focusNode,
                          autofocus: true,
                          enabled: enabled,
                          autocorrect: false,
                          enableSuggestions: false,
                          keyboardType: TextInputType.visiblePassword,
                          textInputAction: TextInputAction.done,
                          onChanged: onChanged,
                          onSubmitted: onSubmitted,
                          // Enter adds a person and keeps the cursor here. Without this Flutter
                          // drops focus on "done".
                          onEditingComplete: () {},
                          decoration: const InputDecoration(
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(vertical: 10),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "Add @name": tapping it or pressing Enter adds the typed name after a lookup.
class _AddRow extends StatelessWidget {
  const _AddRow({
    required this.name,
    required this.checking,
    required this.onTap,
  });
  final String name;
  final bool checking;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final label = name.isEmpty
        ? NewMessageStrings.checking
        : checking
        ? NewMessageStrings.addRowChecking(name)
        : NewMessageStrings.addRow(name);
    return Padding(
      padding: const EdgeInsets.only(top: YapSpace.xs),
      child: Material(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(YapRadius.md),
        child: InkWell(
          borderRadius: BorderRadius.circular(YapRadius.md),
          onTap: checking ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: YapSpace.md,
              vertical: YapSpace.sm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: c.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (checking)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Suggestions extends StatelessWidget {
  const _Suggestions({
    required this.recent,
    required this.fromGroups,
    required this.onPick,
  });
  final List<String> recent;
  final List<String> fromGroups;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    Widget section(String heading, List<String> names) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: YapSpace.md, bottom: YapSpace.xs),
          child: Text(
            heading,
            style: theme.textTheme.labelMedium?.copyWith(color: c.textMuted),
          ),
        ),
        for (final name in names)
          InkWell(
            onTap: () => onPick(name),
            borderRadius: BorderRadius.circular(YapRadius.md),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: YapSpace.xs),
              child: Row(
                children: [
                  YapAvatar(name: name, size: 28),
                  const SizedBox(width: YapSpace.sm),
                  Expanded(child: Text(name, overflow: TextOverflow.ellipsis)),
                ],
              ),
            ),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (recent.isNotEmpty) section(NewMessageStrings.recent, recent),
        if (fromGroups.isNotEmpty)
          section(NewMessageStrings.fromGroups, fromGroups),
      ],
    );
  }
}

/// The composer at the bottom: a pill field and the send button.
class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focusNode,
    required this.label,
    required this.canSend,
    required this.onChanged,
    required this.onSend,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String label;
  final bool canSend;
  final ValueChanged<String> onChanged;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.divider)),
      ),
      padding: const EdgeInsets.fromLTRB(
        YapSpace.md,
        YapSpace.sm,
        YapSpace.sm,
        YapSpace.sm,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              label: label,
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  TextField(
                    key: ValueKey(label),
                    controller: controller,
                    focusNode: focusNode,
                    maxLines: 1,
                    textInputAction: TextInputAction.send,
                    textCapitalization: TextCapitalization.sentences,
                    onChanged: onChanged,
                    onSubmitted: (_) => onSend(),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: c.surfaceRaised,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: YapSpace.lg, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(YapRadius.bubble), borderSide: BorderSide.none),
                    ),
                  ),
                  if (controller.text.isEmpty)
                    Positioned(
                      left: YapSpace.lg,
                      right: YapSpace.lg,
                      child: IgnorePointer(child: ExcludeSemantics(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: c.textMuted)))),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: YapSpace.xs),
          GlowSendButton(
            icon: Icons.arrow_upward,
            active: canSend,
            onPressed: canSend ? onSend : null,
            tooltip: NewMessageStrings.send,
            semanticLabel: NewMessageStrings.send,
          ),
        ],
      ),
    );
  }
}

/// A gentle spring-like entrance (an eased overshoot). Reduced motion jumps straight to the end.
class _SpringIn extends StatelessWidget {
  const _SpringIn({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: YapMotion.duration(context, YapMotion.slow),
      curve: Curves.easeOutBack,
      builder: (context, t, child) => Opacity(
        opacity: t.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, (1 - t) * 24),
          child: child,
        ),
      ),
      child: child,
    );
  }
}
