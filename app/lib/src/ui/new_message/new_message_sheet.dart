// The "New message" sheet: a To: field of chips, suggestions, a thread preview and a composer.
// Nothing is created until the first message is sent. On a phone it is a full-height sheet; on
// wide screens a centred 560 px panel.

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/models.dart';
import '../home_screen.dart' show isTouchPlatform;
import '../strings/new_message.dart';
import '../theme/theme.dart';
import '../theme/glow_send_button.dart';
import '../theme/widgets.dart';
import 'new_message_model.dart';

/// Width from which the sheet is a centred panel.
const double _panelWidth = 560;
const double _wideBreakpoint = 600;

/// Outline widths for the To: field and the composer: 1px at rest, 1.5px focused.
const double _fieldBorderRestingWidth = 1;
const double _fieldBorderFocusedWidth = 1.5;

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
          child: _NewMessageSheet(
            actions: actions,
            initialUsername: initialUsername,
            inDialog: true,
          ),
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
  const _NewMessageSheet({
    required this.actions,
    this.initialUsername,
    this.inDialog = false,
  });
  final String? initialUsername;
  final NewMessageActions actions;
  final bool inDialog;

  @override
  State<_NewMessageSheet> createState() => _NewMessageSheetState();
}

class _NewMessageSheetState extends State<_NewMessageSheet> {
  static const _suggestionLimit = 8;

  late final NewMessageModel model = NewMessageModel(widget.actions)
    ..addListener(_changed);
  final _to = TextEditingController();
  final _toFocus = FocusNode();
  final _groupName = TextEditingController();
  final _body = TextEditingController();
  final _bodyFocus = FocusNode();
  final _toInputKey = GlobalKey();
  String _typingToken = '';
  Suggestions? _cachedSuggestions;
  List<String> _cachedSuggestionNames = const [];
  String? _cachedSuggestionMe;
  int? _cachedSuggestionChatsStamp;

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
    if (!mounted || event is! KeyDownEvent || !(ModalRoute.of(context)?.isCurrent ?? false)) return false;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return true;
    }
    if (_toFocus.hasFocus &&
        event.logicalKey == LogicalKeyboardKey.backspace &&
        _to.text.isEmpty &&
        model.people.isNotEmpty &&
        !model.locked) {
      // Backspace in an empty To: field takes off the last chip.
      model.removeLast();
      return true;
    }
    if (!_bodyFocus.hasFocus ||
        event.logicalKey != LogicalKeyboardKey.enter ||
        HardwareKeyboard.instance.isShiftPressed) {
      return false;
    }
    final composing = _body.value.composing;
    if (composing.isValid && !composing.isCollapsed) return false;
    if (isTouchPlatform) return false;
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

  String get _visibleTo => _to.text;

  void _setTo(String text) {
    _to.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _onToChanged(String value) {
    final separator = RegExp(r'[,\s]').firstMatch(value);
    if (separator != null) {
      final token = value.substring(0, separator.start).trim();
      final rest = value.substring(separator.end);
      _setTo(rest);
      if (token.isNotEmpty) _commitToken(token);
      return;
    }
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
    final typedNow = _visibleTo.trim();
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

  /// The suggestions only change when the people, the chat data or the blocked set change.
  /// Hashing the chat data is cheaper than sorting and copying it on every rebuild.
  Suggestions _suggestions() {
    final actions = model.actions;
    final names = model.names;
    final me = actions.me;
    final chats = actions.chats;
    final stamp = _chatStamp(chats, actions);
    final cached = _cachedSuggestions;
    if (cached != null &&
        me == _cachedSuggestionMe &&
        stamp == _cachedSuggestionChatsStamp &&
        _sameNames(names, _cachedSuggestionNames)) {
      return cached;
    }
    final next = suggestionsFor(
      chats: chats,
      me: me,
      isBlocked: actions.isBlocked,
      exclude: names.toSet(),
      limit: _suggestionLimit,
    );
    _cachedSuggestions = next;
    _cachedSuggestionNames = List.of(names);
    _cachedSuggestionMe = me;
    _cachedSuggestionChatsStamp = stamp;
    return next;
  }

  static int _chatStamp(List<Conversation> chats, NewMessageActions actions) {
    var stamp = Object.hash(chats.length, actions.me);
    for (final c in chats) {
      stamp = Object.hash(
        stamp,
        c.id,
        c.isGroup,
        c.peer,
        c.last?.time.microsecondsSinceEpoch,
      );
      if (c.isGroup) {
        for (final m in c.members) {
          stamp = Object.hash(
            stamp,
            m.username,
            m.active,
            actions.isBlocked(m.username),
          );
        }
      } else {
        stamp = Object.hash(stamp, actions.isBlocked(c.peer));
      }
    }
    return stamp;
  }

  static bool _sameNames(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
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
    // Dialog already accounts for MediaQuery.viewInsets; avoid doubling the inset on wide panels.
    final bottomInset = widget.inDialog ? 0.0 : viewBottom;
    final keyboardOpen = viewBottom > 0;
    final people = model.people;
    final isGroup = model.isGroup;
    final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.6;
    final hideEmptyState = largeText || keyboardOpen;
    final locked = model.locked;
    final visible = _visibleTo.trim();
    final suggestions = _suggestions();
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
        padding: EdgeInsets.only(bottom: bottomInset),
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
              fit: hideEmptyState ? FlexFit.tight : FlexFit.loose,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  YapSpace.lg,
                  YapSpace.lg,
                  YapSpace.lg,
                  YapSpace.md,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextFieldTapRegion(
                      child: _ToField(
                        label: NewMessageStrings.toPrefix,
                        countLabel: isGroup
                            ? NewMessageStrings.count(
                                people.length + 1,
                                maxGroupPeople,
                              )
                            : null,
                        chips: [
                          for (final p in people)
                            _ChipData(
                              name: p.name,
                              refused: isGroup && p.groupCheck != GroupCheck.ok,
                            ),
                        ],
                        controller: _to,
                        focusNode: _toFocus,
                        inputKey: _toInputKey,
                        enabled: !locked,
                        onChanged: _onToChanged,
                        onSubmitted: _onToSubmitted,
                        onRemove: (name) {
                          model.remove(name);
                          _toFocus.requestFocus();
                        },
                      ),
                    ),
                    if (visible.isNotEmpty || model.checkingInput) ...[
                      const SizedBox(height: YapSpace.sm),
                      TextFieldTapRegion(
                        child: _AddRow(
                          name: visible.isEmpty ? _typingToken : visible,
                          checking: model.checkingInput,
                          onTap: () => _commitToken(visible),
                        ),
                      ),
                    ],
                    if (isGroup && people.any((p) => p.groupCheck != GroupCheck.ok)) ...[
                      const SizedBox(height: YapSpace.sm),
                      for (final p in people)
                        if (p.groupCheck != GroupCheck.ok)
                          Padding(
                            padding: const EdgeInsets.only(bottom: YapSpace.xxs),
                            child: Text(
                              '${p.name}: ${p.groupCheck == GroupCheck.refused ? NewMessageStrings.refusedInGroup : NewMessageStrings.unknownInGroup}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: c.danger,
                              ),
                            ),
                          ),
                    ],
                    if (model.notice != null) ...[
                      const SizedBox(height: YapSpace.sm),
                      _Notice(
                        text: model.notice!,
                        error: model.noticeIsError,
                      ),
                    ],
                    if (people.length == 1 && !locked) ...[
                      const SizedBox(height: YapSpace.md),
                      _RequestNote(onAddMore: () => _toFocus.requestFocus()),
                    ],
                    if (!locked && !suggestions.isEmpty)
                      TextFieldTapRegion(
                        child: _Suggestions(
                          recent: suggestions.recent,
                          fromGroups: suggestions.fromGroups,
                          onPick: _addSuggestion,
                        ),
                      ),
                    if (isGroup && !locked) ...[
                      const SizedBox(height: YapSpace.lg),
                      _GroupNameField(controller: _groupName, enabled: !locked),
                    ],
                  ],
                ),
              ),
            ),
            if (!hideEmptyState)
              Expanded(
                child: Center(
                  child: YapEmptyState(
                    scene: YapScene.quiet,
                    title: NewMessageStrings.emptyTitle,
                    message: NewMessageStrings.emptyMessage,
                  ),
                ),
              ),
            TextFieldTapRegion(
              child: _Composer(
                controller: _body,
                focusNode: _bodyFocus,
                label: composerLabel,
                canSend: model.canSend,
                onSend: _send,
              ),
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
          padding: const EdgeInsets.fromLTRB(
            YapSpace.lg,
            YapSpace.xs,
            YapSpace.md,
            YapSpace.sm,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        title,
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    const SizedBox(height: YapSpace.xxs),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: c.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: YapSpace.sm),
              TextButton(
                onPressed: onCancel,
                child: const Text(NewMessageStrings.cancel),
              ),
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

/// The To: field: a label row with the group count, then one rounded field holding the chosen
/// people as accent-tinted chips and the inline username input.
class _ToField extends StatelessWidget {
  const _ToField({
    required this.label,
    this.countLabel,
    required this.chips,
    required this.controller,
    required this.focusNode,
    required this.inputKey,
    required this.enabled,
    required this.onChanged,
    required this.onSubmitted,
    required this.onRemove,
  });

  final String label;
  final String? countLabel;
  final List<_ChipData> chips;
  final TextEditingController controller;
  final FocusNode focusNode;

  /// Keeps the input's element and focus alive while chips move around it between rows.
  final GlobalKey inputKey;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    final labelStyle = theme.textTheme.labelMedium?.copyWith(
      color: c.textMuted,
      fontWeight: FontWeight.w600,
    );
    final chipStyle = theme.textTheme.labelLarge?.copyWith(
      color: c.onAccentSoft,
    );
    final hintStyle = theme.textTheme.bodyLarge?.copyWith(color: c.textMuted);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);

    double measure(String text, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: textDirection,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    final promptWidth = measure(NewMessageStrings.toLabel, hintStyle);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(
            left: YapSpace.xs,
            right: YapSpace.xs,
            bottom: YapSpace.xs,
          ),
          child: Row(
            children: [
              Expanded(child: Text(label, style: labelStyle)),
              if (countLabel != null)
                Text(
                  countLabel!,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: c.textMuted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
        ),
        ListenableBuilder(
          listenable: focusNode,
          builder: (context, _) {
            final focused = focusNode.hasFocus;
            final borderWidth = focused
                ? _fieldBorderFocusedWidth
                : _fieldBorderRestingWidth;
            final outline = !enabled
                ? c.divider
                : focused
                ? c.accent
                : c.border.withAlpha(0x66);
            return Container(
              key: const ValueKey('to-field'),
              padding: EdgeInsets.all(
                YapSpace.sm - (borderWidth - _fieldBorderRestingWidth),
              ),
              decoration: BoxDecoration(
                color: c.surfaceRaised,
                borderRadius: BorderRadius.circular(YapRadius.md),
                border: Border.all(color: outline, width: borderWidth),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final maxWidth = constraints.maxWidth;
                  final chipWidgets = <Widget>[];
                  final chipWidths = <double>[];
                  for (final chip in chips) {
                    final textWidth = measure(chip.name, chipStyle);
                    final natural =
                        YapSpace.sm +
                        24 +
                        YapSpace.xs +
                        textWidth +
                        YapSpace.xs +
                        YapSpace.tapTarget;
                    final width = math.min(maxWidth, natural);
                    chipWidths.add(width);
                    chipWidgets.add(
                      _PersonChip(
                        data: chip,
                        style: chipStyle,
                        enabled: enabled,
                        width: width,
                        onRemove: () => onRemove(chip.name),
                      ),
                    );
                  }

                  final input = Semantics(
                    key: inputKey,
                    label: NewMessageStrings.toLabel,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: YapSpace.tapTarget,
                      ),
                      child: TextField(
                        controller: controller,
                        focusNode: focusNode,
                        enabled: enabled,
                        autofocus: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.visiblePassword,
                        textInputAction: TextInputAction.done,
                        onChanged: onChanged,
                        onSubmitted: onSubmitted,
                        onTapOutside: (_) {},
                        // Enter adds a person and keeps the cursor here. Without this Flutter
                        // drops focus on "done".
                        onEditingComplete: () {},
                        maxLines: 1,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: enabled ? c.text : c.textMuted,
                        ),
                        cursorColor: c.accent,
                        decoration: InputDecoration(
                          hint: chips.isEmpty
                              ? ExcludeSemantics(
                                  child: Text(
                                    NewMessageStrings.toLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: hintStyle,
                                  ),
                                )
                              : null,
                          filled: false,
                          isDense: true,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          disabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          errorBorder: InputBorder.none,
                          focusedErrorBorder: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: YapSpace.md,
                            horizontal: 0,
                          ),
                          counterText: '',
                        ),
                      ),
                    ),
                  );

                  return _flow(
                    maxWidth: maxWidth,
                    chipWidgets: chipWidgets,
                    chipWidths: chipWidths,
                    input: input,
                    minInputWidth: math.min(
                      maxWidth,
                      promptWidth + YapSpace.xs,
                    ),
                  );
                },
              ),
            );
          },
        ),
      ],
    );
  }

  /// Lays the chips out in rows and lets the input take the rest of the last chip row when it has
  /// room for the prompt, or a full row of its own when it does not.
  Widget _flow({
    required double maxWidth,
    required List<Widget> chipWidgets,
    required List<double> chipWidths,
    required Widget input,
    required double minInputWidth,
  }) {
    const gap = YapSpace.xs;
    final rows = <Widget>[];
    var current = <Widget>[];
    var used = 0.0;

    void flush() {
      if (current.isEmpty) return;
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: current,
        ),
      );
      current = <Widget>[];
      used = 0;
    }

    for (var i = 0; i < chipWidgets.length; i++) {
      final width = chipWidths[i];
      if (current.isNotEmpty && used + gap + width > maxWidth) flush();
      if (current.isNotEmpty) {
        current.add(const SizedBox(width: gap));
        used += gap;
      }
      current.add(SizedBox(width: width, child: chipWidgets[i]));
      used += width;
    }

    if (current.isEmpty) {
      current.add(Expanded(child: input));
    } else if (maxWidth - used - gap >= minInputWidth) {
      current.add(const SizedBox(width: gap));
      current.add(Expanded(child: input));
    } else {
      flush();
      current.add(Expanded(child: input));
    }
    rows.add(
      Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: current,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const SizedBox(height: gap),
          rows[i],
        ],
      ],
    );
  }
}

class _PersonChip extends StatelessWidget {
  const _PersonChip({
    required this.data,
    required this.style,
    required this.enabled,
    required this.width,
    required this.onRemove,
  });

  final _ChipData data;
  final TextStyle? style;
  final bool enabled;
  final double width;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final removeLabel = NewMessageStrings.removeChip(data.name);
    return SizedBox(
      width: width,
      child: Material(
        color: c.accentSoft,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(YapRadius.pill),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: YapSpace.tapTarget),
          child: Row(
            children: [
              const SizedBox(width: YapSpace.sm),
              SizedBox(
                width: 24,
                height: 24,
                child: data.refused
                    ? Icon(Icons.error_outline, size: 20, color: c.danger)
                    : ExcludeSemantics(
                        child: YapAvatar(name: data.name, size: 24),
                      ),
              ),
              const SizedBox(width: YapSpace.xs),
              Expanded(
                child: Text(
                  data.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
              const SizedBox(width: YapSpace.xs),
              Tooltip(
                message: removeLabel,
                child: YapPressable(
                  semanticLabel: removeLabel,
                  onTap: enabled ? onRemove : null,
                  borderRadius: BorderRadius.circular(YapRadius.pill),
                  child: SizedBox(
                    width: YapSpace.tapTarget,
                    height: YapSpace.tapTarget,
                    child: Icon(
                      Icons.close,
                      size: 18,
                      color: enabled ? c.onAccentSoft : c.textMuted,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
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
    final theme = Theme.of(context);
    final c = context.yap;
    final label = name.isEmpty
        ? NewMessageStrings.checking
        : checking
        ? NewMessageStrings.addRowChecking(name)
        : NewMessageStrings.addRow(name);
    return YapPressable(
      onTap: checking ? null : onTap,
      borderRadius: BorderRadius.circular(YapRadius.md),
      decoration: BoxDecoration(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(YapRadius.md),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: YapSpace.md,
        vertical: YapSpace.sm,
      ),
      child: Row(
        children: [
          Icon(
            Icons.add,
            size: 20,
            color: checking ? c.textMuted : c.accent,
          ),
          const SizedBox(width: YapSpace.sm),
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: checking ? c.textMuted : c.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (checking)
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: c.accent,
              ),
            ),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text, required this.error});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (error) ...[
            Icon(Icons.error_outline, size: 18, color: c.danger),
            const SizedBox(width: YapSpace.xs),
          ],
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: error ? c.danger : c.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RequestNote extends StatelessWidget {
  const _RequestNote({required this.onAddMore});
  final VoidCallback onAddMore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    return Container(
      padding: const EdgeInsets.fromLTRB(
        YapSpace.md,
        YapSpace.md,
        YapSpace.md,
        YapSpace.xs,
      ),
      decoration: BoxDecoration(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(YapRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 18, color: c.textMuted),
              const SizedBox(width: YapSpace.xs),
              Expanded(
                child: Text(
                  NewMessageStrings.requestNote,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: c.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: YapSpace.xs),
          TextButton(
            onPressed: onAddMore,
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, YapSpace.tapTarget),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              alignment: Alignment.centerLeft,
            ),
            child: const Text(NewMessageStrings.addMoreHint),
          ),
        ],
      ),
    );
  }
}

class _GroupNameField extends StatelessWidget {
  const _GroupNameField({required this.controller, required this.enabled});
  final TextEditingController controller;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(
            left: YapSpace.xs,
            right: YapSpace.xs,
            bottom: YapSpace.xs,
          ),
          child: Text(
            NewMessageStrings.groupName,
            style: theme.textTheme.labelMedium?.copyWith(
              color: c.textMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Semantics(
          label: NewMessageStrings.groupName,
          child: TextField(
            key: ValueKey(NewMessageStrings.groupName),
            controller: controller,
            enabled: enabled,
            textCapitalization: TextCapitalization.sentences,
            maxLength: 64,
            style: theme.textTheme.bodyLarge?.copyWith(color: c.text),
            cursorColor: c.accent,
            decoration: const InputDecoration(counterText: ''),
          ),
        ),
      ],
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
          padding: const EdgeInsets.fromLTRB(
            YapSpace.xs,
            YapSpace.lg,
            YapSpace.xs,
            YapSpace.xs,
          ),
          child: Text(
            heading,
            style: theme.textTheme.labelMedium?.copyWith(
              color: c.textMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        for (final name in names)
          YapPressable(
            onTap: () => onPick(name),
            borderRadius: BorderRadius.circular(YapRadius.md),
            padding: const EdgeInsets.symmetric(
              horizontal: YapSpace.sm,
              vertical: YapSpace.xs,
            ),
            child: Row(
              children: [
                ExcludeSemantics(child: YapAvatar(name: name, size: 28)),
                const SizedBox(width: YapSpace.sm),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge,
                  ),
                ),
                Icon(Icons.add, size: 20, color: c.textMuted),
              ],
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
    required this.onSend,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String label;
  final bool Function(String text) canSend;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final pillBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(YapRadius.pill),
      borderSide: BorderSide.none,
    );
    final enabledBorder = pillBorder.copyWith(
      borderSide: BorderSide(
        color: c.border.withAlpha(0x66),
        width: _fieldBorderRestingWidth,
      ),
    );
    final focusedBorder = pillBorder.copyWith(
      borderSide: BorderSide(color: c.accent, width: _fieldBorderFocusedWidth),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.divider)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          YapSpace.lg,
          YapSpace.sm,
          YapSpace.lg,
          YapSpace.md,
        ),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                label: label,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: YapSpace.tapTarget,
                  ),
                  child: TextField(
                    key: ValueKey(label),
                    controller: controller,
                    focusNode: focusNode,
                    maxLines: 1,
                    textInputAction: TextInputAction.send,
                    textCapitalization: TextCapitalization.sentences,
                    onSubmitted: (_) => onSend(),
                    onTapOutside: (_) {},
                    style: theme.textTheme.bodyLarge?.copyWith(color: c.text),
                    cursorColor: c.accent,
                    decoration: InputDecoration(
                      hint: ExcludeSemantics(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: c.textMuted,
                          ),
                        ),
                      ),
                      filled: true,
                      fillColor: c.surfaceRaised,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: YapSpace.lg,
                        vertical: YapSpace.md,
                      ),
                      border: enabledBorder,
                      enabledBorder: enabledBorder,
                      focusedBorder: focusedBorder,
                      disabledBorder: pillBorder,
                      counterText: '',
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: YapSpace.sm),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) {
                final send = canSend(value.text);
                return GlowSendButton(
                  icon: Icons.arrow_upward,
                  active: send,
                  onPressed: send ? onSend : null,
                  tooltip: NewMessageStrings.send,
                  semanticLabel: NewMessageStrings.send,
                );
              },
            ),
          ],
        ),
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
