// The action menu. A long-press on a target (phones) lifts it over a dimmed, blurred backdrop and
// opens its actions beside it. A right-click (desktop) opens a compact menu at the cursor, and the
// "..." button does the same from the target's side. The keyboard opens it with the Menu key or
// Shift+F10; arrows move, Enter chooses, Escape closes and gives focus back. Screen readers get every
// action as a custom semantics action on the target, and the open menu is a labelled route.
//
// Use [YapMenuTarget] around a row or a message. Use [showYapActionMenu] to open the menu from any
// other place (it is what the target calls).

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../strings/menu.dart';
import '../theme/glass_bar.dart';
import '../theme/haptics.dart';
import '../theme/theme.dart';

/// How long a press must last to open the menu on a phone.
const Duration yapLongPressDelay = Duration(milliseconds: 350);

/// Shares a gesture arena team between a horizontal swipe row and the menu targets inside it,
/// so a swipe that passes the touch slop wins the arena at once instead of racing the long press.
class YapSwipeGestureScope extends InheritedWidget {
  const YapSwipeGestureScope({super.key, required this.team, required super.child});

  final GestureArenaTeam team;

  static GestureArenaTeam? maybeTeamOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<YapSwipeGestureScope>()?.team;

  @override
  bool updateShouldNotify(YapSwipeGestureScope oldWidget) => oldWidget.team != team;
}

/// Space between the lifted target and the menu.
const double _gap = 8;

/// Pointer travel on the menu that dismisses it: sideways out, or down when the menu is at rest.
const double _dismissSwipeX = 60;
const double _dismissSwipeDown = 80;

/// Keep the menu this far from the screen edges (on top of the safe area).
const double _edge = 16;

/// Width of the menu: as wide as the screen allows, between these two.
const double _minWidth = 240;
const double _maxWidth = 280;

/// One entry of a menu.
sealed class YapMenuEntry {
  const YapMenuEntry();
}

/// A row that does something. [enabled] false shows it, dimmed, and skips it on the keyboard.
class YapMenuAction extends YapMenuEntry {
  const YapMenuAction({
    required this.label,
    required this.icon,
    required this.onTap,
    this.destructive = false,
    this.enabled = true,
    this.semanticsLabel,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  /// Deletes or blocks: the label and icon take the danger colour.
  final bool destructive;
  final bool enabled;

  /// What a screen reader says, when it should differ from [label].
  final String? semanticsLabel;
}

/// A thin line between groups of rows.
class YapMenuDivider extends YapMenuEntry {
  const YapMenuDivider();
}

/// Any widget at the top or in between the rows: the reaction bar, or a short note.
class YapMenuHeader extends YapMenuEntry {
  const YapMenuHeader(this.child);
  final Widget child;
}

/// A row that opens a list of its own rows in the same menu. A "Back" row returns.
class YapMenuSubmenu extends YapMenuEntry {
  const YapMenuSubmenu({required this.label, required this.icon, required this.entries});
  final String label;
  final IconData icon;
  final List<YapMenuEntry> entries;
}

/// A reaction picker whose choices close the menu just like the other actions.
class YapMenuReactions extends YapMenuEntry {
  const YapMenuReactions({this.selected, required this.onPick});
  final String? selected;
  final ValueChanged<String> onPick;
}

/// The reactions offered on a message. Chosen with a tap; [selected] is drawn filled.
class YapReactionBar extends StatelessWidget {
  const YapReactionBar({super.key, this.emojis = defaultEmojis, this.selected, required this.onPick});

  static const defaultEmojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

  final List<String> emojis;
  final String? selected;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm, vertical: YapSpace.xs),
      child: Wrap(
        alignment: WrapAlignment.spaceEvenly,
        children: [
          for (final e in emojis)
            _ReactionButton(
              emoji: e,
              selected: e == selected,
              onPick: onPick,
            ),
        ],
      ),
    );
  }
}

class _ReactionButton extends StatefulWidget {
  const _ReactionButton({
    required this.emoji,
    required this.selected,
    required this.onPick,
  });

  final String emoji;
  final bool selected;
  final ValueChanged<String> onPick;

  @override
  State<_ReactionButton> createState() => _ReactionButtonState();
}

class _ReactionButtonState extends State<_ReactionButton> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed != value && mounted) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: MenuStrings.reactWith(widget.emoji),
      onTap: () => widget.onPick(widget.emoji),
      excludeSemantics: true,
      child: InkResponse(
        onTap: () => widget.onPick(widget.emoji),
        onHighlightChanged: _setPressed,
        radius: 22,
        customBorder: const CircleBorder(),
        child: AnimatedScale(
          scale: _pressed ? 0.92 : 1.0,
          duration: YapMotion.duration(context, YapMotion.fast),
          curve: YapMotion.enter,
          child: Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.selected ? c.accentSoft : null,
            ),
            child: Text(widget.emoji, style: const TextStyle(fontSize: 22)),
          ),
        ),
      ),
    );
  }
}

/// Opens the menu for [entries]. Give [lifted] (phones: the target is lifted and the rest is dimmed
/// and blurred) and [anchor], the target's rect on screen. Without [lifted] the menu is compact, with
/// no backdrop: it sits below [anchor], or at [position] when that is given (a right-click, at the
/// cursor). Completes when the menu closes; the chosen action runs after it closes.
///
/// This lives in the root overlay, not in a Navigator page route: a route pop on the web could
/// expose an empty frame, and the backdrop is painted on its own layer over the screen.
Future<void> showYapActionMenu(
  BuildContext context, {
  required List<YapMenuEntry> entries,
  Rect? anchor,
  Offset? position,
  Widget? lifted,
  bool transparentLift = false,
}) {
  assert(anchor != null || position != null, 'Give an anchor or a position.');
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return Future<void>.value();
  final reduced = YapMotion.reduced(context);
  // Focus goes back to whatever had it, once the menu is gone.
  final before = FocusManager.instance.primaryFocus;
  final completer = Completer<VoidCallback?>();
  var closed = false;
  late final OverlayEntry entry;
  void onClosed(VoidCallback? chosen) {
    if (closed) return;
    closed = true;
    try {
      entry.remove();
    } finally {
      entry.dispose();
      if (!completer.isCompleted) completer.complete(chosen);
    }
  }
  entry = OverlayEntry(
    builder: (_) => _MenuHost(
      entries: entries,
      anchor: anchor,
      position: position,
      lifted: lifted,
      transparentLift: transparentLift,
      reduced: reduced,
      onClosed: onClosed,
    ),
  );
  overlay.insert(entry);
  return completer.future.then((chosen) {
    if (before != null && before.context != null) before.requestFocus();
    chosen?.call();
  });
}

/// Shared lazy listener for [SemanticsBinding.semanticsEnabled] so mounting dozens of
/// [YapMenuTarget] rows during fast scroll never churns the global binding listener list.
class _SharedSemanticsFlag extends ValueNotifier<bool> {
  _SharedSemanticsFlag._() : super(SemanticsBinding.instance.semanticsEnabled) {
    SemanticsBinding.instance.addSemanticsEnabledListener(_sync);
  }

  static _SharedSemanticsFlag? _instance;
  static _SharedSemanticsFlag get instance => _instance ??= _SharedSemanticsFlag._();

  void _sync() {
    final enabled = SemanticsBinding.instance.semanticsEnabled;
    if (value != enabled) value = enabled;
  }
}

/// Wraps a [child] so that a long-press (phones), a right-click (desktop) or the Menu key or
/// Shift+F10 (keyboard) opens [entries] (or lazily built [entriesBuilder]). Screen readers get the
/// same actions as custom semantics actions. [showMoreButton] adds a "..." button beside the child,
/// shown on hover.
class YapMenuTarget extends StatefulWidget {
  const YapMenuTarget({
    super.key,
    required this.child,
    this.entries,
    this.entriesBuilder,
    this.lifted,
    this.transparentLift = false,
    this.showMoreButton = false,
    this.moreLabel,
  }) : assert(
         entries != null || entriesBuilder != null,
         'Give entries or entriesBuilder.',
       );

  final Widget child;

  /// The menu's entries, read when the menu opens.
  final List<YapMenuEntry>? entries;

  /// Optional lazy builder for the menu's entries, evaluated only when opening the menu or when
  /// assistive semantics are active.
  final List<YapMenuEntry> Function()? entriesBuilder;

  /// What is shown lifted over the backdrop. Defaults to [child].
  final Widget? lifted;

  /// Whether the lifted target renders without an opaque card backdrop (for chat bubbles).
  final bool transparentLift;

  /// A "..." button beside the child (desktop). Its tooltip is [moreLabel].
  final bool showMoreButton;
  final String? moreLabel;

  @override
  State<YapMenuTarget> createState() => _YapMenuTargetState();
}

class _YapMenuTargetState extends State<YapMenuTarget> {
  /// Targets hovered at the same time: the browser's own menu stays off until the last one is left.
  static int _browserMenuHolds = 0;
  static bool _browserMenuDisabled = false;
  static Timer? _browserMenuEnableTimer;

  bool _hovered = false;
  bool _moreFocused = false;
  bool _holdsBrowserMenu = false;
  final ValueNotifier<bool> _moreVisible = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    _SharedSemanticsFlag.instance.addListener(_onSemanticsChanged);
  }

  @override
  void didUpdateWidget(YapMenuTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showMoreButton != widget.showMoreButton) {
      if (!widget.showMoreButton) {
        _moreFocused = false;
        _moreVisible.value = false;
      } else {
        _moreVisible.value = _hovered || _moreFocused;
      }
    }
  }

  void _onSemanticsChanged() {
    if (mounted) setState(() {});
  }

  void _holdBrowserMenu() {
    if (!kIsWeb || _holdsBrowserMenu) return;
    _holdsBrowserMenu = true;
    _browserMenuHolds++;
    _browserMenuEnableTimer?.cancel();
    _browserMenuEnableTimer = null;
    if (!_browserMenuDisabled) {
      _browserMenuDisabled = true;
      BrowserContextMenu.disableContextMenu();
    }
  }

  void _releaseBrowserMenu() {
    if (!kIsWeb || !_holdsBrowserMenu) return;
    _holdsBrowserMenu = false;
    if (--_browserMenuHolds <= 0) {
      _browserMenuHolds = 0;
      _browserMenuEnableTimer?.cancel();
      _browserMenuEnableTimer = Timer(const Duration(milliseconds: 150), () {
        _browserMenuEnableTimer = null;
        if (_browserMenuHolds == 0 && _browserMenuDisabled) {
          _browserMenuDisabled = false;
          BrowserContextMenu.enableContextMenu();
        }
      });
    }
  }

  @override
  void dispose() {
    _SharedSemanticsFlag.instance.removeListener(_onSemanticsChanged);
    _moreVisible.dispose();
    // A target that goes away while the pointer is on it gets no exit event: give the browser its menu back.
    _releaseBrowserMenu();
    super.dispose();
  }

  List<YapMenuEntry> _resolveEntries() =>
      widget.entries ?? widget.entriesBuilder!();

  /// The enabled actions from [entries].
  List<YapMenuAction> _enabledActions(List<YapMenuEntry> entries) => [
    for (final e in _flatten(entries))
      if (e.enabled) e,
  ];

  /// Opens the menu. [position] (a cursor) makes it compact at that point; otherwise it is anchored
  /// to this target's rect, and [lift] lifts the target over the backdrop.
  Future<void> _open({Offset? position, bool lift = false}) async {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final entries = _resolveEntries();
    if (_enabledActions(entries).isEmpty) return;
    await showYapActionMenu(
      context,
      entries: entries,
      anchor: position == null ? rect : null,
      position: position,
      lifted: lift ? (widget.lifted ?? widget.child) : null,
      transparentLift: widget.transparentLift,
    );
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final shiftF10 = key == LogicalKeyboardKey.f10 && HardwareKeyboard.instance.isShiftPressed;
    if (key == LogicalKeyboardKey.contextMenu || shiftF10) {
      _open();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final semanticsOn = SemanticsBinding.instance.semanticsEnabled;
    final List<YapMenuAction>? eagerActions =
        widget.entries != null ? _enabledActions(widget.entries!) : null;
    final List<YapMenuAction>? semanticsActions = eagerActions ??
        (semanticsOn ? _enabledActions(_resolveEntries()) : null);
    final bool hasMoreAction = eagerActions?.isNotEmpty ?? true;
    final swipeTeam = YapSwipeGestureScope.maybeTeamOf(context);
    Widget body = widget.child;

    body = Semantics(
      container: true,
      customSemanticsActions: semanticsActions == null
          ? null
          : <CustomSemanticsAction, VoidCallback>{
              for (final a in semanticsActions)
                CustomSemanticsAction(label: a.semanticsLabel ?? a.label): a.onTap,
            },
      child: body,
    );

    body = RawGestureDetector(
      key: ValueKey<GestureArenaTeam?>(swipeTeam),
      behavior: HitTestBehavior.opaque,
      gestures: {
        LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(duration: yapLongPressDelay),
          (recognizer) {
            if (swipeTeam != null && recognizer.team == null) recognizer.team = swipeTeam;
            recognizer.onLongPressStart = (_) {
              Haptics.tick();
              _open(lift: true);
            };
          },
        ),
      },
      child: body,
    );

    body = Listener(
      onPointerDown: (event) {
        final secondary = event.kind == PointerDeviceKind.mouse && (event.buttons & kSecondaryMouseButton) != 0;
        if (secondary) _open(position: event.position);
      },
      child: body,
    );

    body = Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKey, child: body);

    if (widget.showMoreButton) {
      final c = context.yap;
      final button = Focus(
        onFocusChange: (f) {
          _moreFocused = f;
          _moreVisible.value = _hovered || _moreFocused;
        },
        child: IconButton(
          tooltip: widget.moreLabel ?? MenuStrings.moreActions,
          icon: Icon(Icons.more_horiz, color: c.textMuted),
          onPressed: hasMoreAction ? () => _open() : null,
        ),
      );
      body = Row(
        children: [
          Expanded(child: body),
          ValueListenableBuilder<bool>(
            valueListenable: _moreVisible,
            child: button,
            builder: (context, visible, child) => AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: YapMotion.duration(context, YapMotion.fast),
              child: IgnorePointer(ignoring: !visible, child: child),
            ),
          ),
        ],
      );
    }

    final isPureTouchNative =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    if (isPureTouchNative && !widget.showMoreButton) {
      return body;
    }

    return MouseRegion(
      onEnter: (_) {
        _hovered = true;
        if (widget.showMoreButton) _moreVisible.value = true;
        // On the web the browser's own menu would open on top of ours.
        _holdBrowserMenu();
      },
      onExit: (_) {
        _hovered = false;
        if (widget.showMoreButton) _moreVisible.value = _moreFocused;
        _releaseBrowserMenu();
      },
      child: body,
    );
  }
}

/// Every action in [entries], including the ones inside submenus.
Iterable<YapMenuAction> _flatten(List<YapMenuEntry> entries) sync* {
  for (final e in entries) {
    switch (e) {
      case YapMenuAction():
        yield e;
      case YapMenuSubmenu():
        yield* _flatten(e.entries);
      case YapMenuReactions():
        for (final emoji in YapReactionBar.defaultEmojis) {
          yield YapMenuAction(label: MenuStrings.reactWith(emoji), icon: Icons.emoji_emotions_outlined, onTap: () => e.onPick(emoji));
        }
      case YapMenuDivider() || YapMenuHeader():
        break;
    }
  }
}

// ------------------------------------------------------------------ the overlay

/// Hosts the menu in the root overlay. Owns the entrance/exit animation and closes the overlay
/// entry once the exit has finished. There is no Navigator route, so closing cannot leave a
/// blank route frame or pop the screen underneath.
class _MenuHost extends StatefulWidget {
  const _MenuHost({
    required this.entries,
    required this.reduced,
    required this.onClosed,
    this.anchor,
    this.position,
    this.lifted,
    this.transparentLift = false,
  });

  final List<YapMenuEntry> entries;
  final Rect? anchor;
  final Offset? position;
  final Widget? lifted;
  final bool transparentLift;
  final bool reduced;
  final ValueChanged<VoidCallback?> onClosed;

  @override
  State<_MenuHost> createState() => _MenuHostState();
}

class _MenuHostState extends State<_MenuHost> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _animation;
  late final FocusScopeNode _scopeNode;
  bool _closing = false;
  bool _notified = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scopeNode = FocusScopeNode(debugLabel: 'Yap action menu');
    _animation = AnimationController(
      vsync: this,
      duration: widget.reduced ? YapMotion.fast : YapMotion.medium,
      reverseDuration: widget.reduced ? Duration.zero : YapMotion.fast,
    )..forward();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _animation.dispose();
    _scopeNode.dispose();
    if (!_notified) {
      _notified = true;
      final onClosed = widget.onClosed;
      // The overlay can go away (for example, the whole app is torn down) while the menu is open.
      // Let the owner remove and dispose the entry once the disposal is over.
      scheduleMicrotask(() => onClosed(null));
    }
    super.dispose();
  }

  /// The system back gesture or browser back closes the menu instead of popping the page below it.
  @override
  Future<bool> didPopRoute() async {
    _close();
    return true;
  }

  void _close([VoidCallback? action]) {
    if (_closing) return;
    _closing = true;
    _animation.reverse().whenComplete(() {
      if (mounted && !_notified) {
        _notified = true;
        widget.onClosed(action);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return FocusScope(
      node: _scopeNode,
      child: _MenuOverlay(
        entries: widget.entries,
        anchor: widget.anchor,
        position: widget.position,
        lifted: widget.lifted,
        transparentLift: widget.transparentLift,
        animation: _animation,
        reduced: widget.reduced,
        onDismiss: () => _close(),
        onChoose: (action) => _close(action),
      ),
    );
  }
}

class _MenuOverlay extends StatelessWidget {
  const _MenuOverlay({
    required this.entries,
    required this.animation,
    required this.reduced,
    required this.onDismiss,
    required this.onChoose,
    this.anchor,
    this.position,
    this.lifted,
    this.transparentLift = false,
  });

  final List<YapMenuEntry> entries;
  final Rect? anchor;
  final Offset? position;
  final Widget? lifted;
  final bool transparentLift;
  final Animation<double> animation;
  final bool reduced;
  final VoidCallback onDismiss;
  final ValueChanged<VoidCallback> onChoose;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final screen = MediaQuery.sizeOf(context);
    final insets = EdgeInsets.fromLTRB(
      MediaQuery.paddingOf(context).left,
      MediaQuery.paddingOf(context).top,
      MediaQuery.paddingOf(context).right,
      math.max(MediaQuery.paddingOf(context).bottom, MediaQuery.viewInsetsOf(context).bottom),
    );
    final width = math.min(_maxWidth, math.max(_minWidth, screen.width - 2 * _edge));
    final lift = lifted != null && anchor != null;
    final blur = lift && GlassBar.blurAllowed(context);

    final panel = _MenuPanel(entries: entries, onDismiss: onDismiss, onChoose: onChoose);
    final origin = _originAlignment(screen, insets, width);
    final menuLayer = CustomSingleChildLayout(
      delegate: _MenuLayout(anchor: anchor, position: position, insets: insets, width: width),
      child: _Entrance(
        animation: animation,
        reduced: reduced,
        alignment: origin,
        child: panel,
      ),
    );

    return BlockSemantics(
      child: Material(
        type: MaterialType.transparency,
        child: SizedBox.expand(
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onDismiss,
                  onHorizontalDragEnd: (d) {
                    if (d.primaryVelocity != null && d.primaryVelocity!.abs() > 300) onDismiss();
                  },
                  onVerticalDragEnd: (d) {
                    if (d.primaryVelocity != null && d.primaryVelocity!.abs() > 300) onDismiss();
                  },
                  child: _Backdrop(animation: animation, lift: lift, blur: blur, scrim: c.scrim),
                ),
              ),
              if (lift)
                Positioned.fromRect(
                  rect: anchor!,
                  child: FadeTransition(
                    opacity: animation,
                    child: AnimatedBuilder(
                      animation: animation,
                      builder: (context, child) {
                        final t = reduced ? 0.0 : Curves.easeOut.transform(animation.value);
                        return Transform.scale(scale: 1 + 0.03 * t, child: child);
                      },
                      // The lifted copy is for looking at; the backdrop beneath takes the taps that close the menu.
                      child: transparentLift
                          ? IgnorePointer(
                              child: ExcludeSemantics(
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: SizedBox.expand(child: lifted),
                                ),
                              ),
                            )
                          : DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(YapRadius.md),
                                boxShadow: YapElevation.layered(c.brightness),
                              ),
                              child: IgnorePointer(
                                child: ExcludeSemantics(
                                  child: Material(
                                    color: c.surface,
                                    borderRadius: BorderRadius.circular(YapRadius.md),
                                    clipBehavior: Clip.antiAlias,
                                    child: SizedBox.expand(child: lifted),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
              menuLayer,
            ],
          ),
        ),
      ),
    );
  }

  Alignment _originAlignment(Size screen, EdgeInsets insets, double width) {
    final minX = insets.left + _edge;
    final maxX = math.max(minX, screen.width - insets.right - _edge - width);
    final a = anchor;
    if (a != null) {
      final menuLeft = math.min(math.max(a.center.dx - width / 2, minX), maxX);
      final relX = width > 0
          ? (((a.center.dx - menuLeft) / width) * 2 - 1).clamp(-1.0, 1.0)
          : 0.0;
      final roomBelow = screen.height - insets.bottom - (a.bottom + _gap);
      final roomAbove = a.top - _gap - insets.top;
      final opensBelow = roomBelow >= 240 || roomBelow >= roomAbove;
      return Alignment(relX, opensBelow ? -1.0 : 1.0);
    }
    final p = position!;
    final menuLeft = math.min(math.max(p.dx, minX), maxX);
    final relX = width > 0
        ? (((p.dx - menuLeft) / width) * 2 - 1).clamp(-1.0, 1.0)
        : -1.0;
    final roomBelow = screen.height - insets.bottom - p.dy;
    final roomAbove = p.dy - insets.top;
    final opensBelow = roomBelow >= 240 || roomBelow >= roomAbove;
    return Alignment(relX, opensBelow ? -1.0 : 1.0);
  }
}

/// The dim (and, when allowed, static blur) behind a lifted target. A compact menu has none.
/// Only opacity animates; the blur radius stays fixed, so no dismissal frame asks the engine to
/// rebuild a full-screen blur from a zero radius.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.animation, required this.lift, required this.blur, required this.scrim});
  final Animation<double> animation;
  final bool lift;
  final bool blur;
  final Color scrim;

  @override
  Widget build(BuildContext context) {
    if (!lift) return const SizedBox.expand();
    final dim = ColoredBox(color: scrim);
    if (!blur) return FadeTransition(opacity: animation, child: dim);
    return FadeTransition(
      opacity: animation,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: dim,
      ),
    );
  }
}

/// Origin-aware subtle scale-and-fade entrance of the menu, and a plain fade under reduce-motion.
class _Entrance extends StatefulWidget {
  const _Entrance({
    required this.animation,
    required this.reduced,
    required this.alignment,
    required this.child,
  });

  final Animation<double> animation;
  final bool reduced;
  final Alignment alignment;
  final Widget child;

  @override
  State<_Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<_Entrance> {
  static final Animatable<double> _scaleTween = Tween<double>(
    begin: 0.94,
    end: 1.0,
  );

  late CurvedAnimation _curve;
  late Animation<double> _scale;

  void _bind() {
    _curve = CurvedAnimation(parent: widget.animation, curve: YapMotion.enter);
    _scale = _scaleTween.animate(_curve);
  }

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(_Entrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _curve.dispose();
      _bind();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fade = FadeTransition(opacity: widget.animation, child: widget.child);
    if (widget.reduced) return fade;
    return FadeTransition(
      opacity: widget.animation,
      child: ScaleTransition(
        scale: _scale,
        alignment: widget.alignment,
        child: widget.child,
      ),
    );
  }
}

/// Places the menu. Next to an anchor it goes below, or above when there is more room there, and is
/// kept on the screen inside the safe area. At a position (a cursor) its top left corner goes there,
/// moved back on screen when it would run off the edge.
class _MenuLayout extends SingleChildLayoutDelegate {
  _MenuLayout({required this.anchor, required this.position, required this.insets, required this.width});

  final Rect? anchor;
  final Offset? position;
  final EdgeInsets insets;
  final double width;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints(
    minWidth: width,
    maxWidth: width,
    maxHeight: math.max(0, constraints.maxHeight - insets.vertical - 2 * _edge),
  );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final minX = insets.left + _edge;
    final maxX = math.max(minX, size.width - insets.right - _edge - childSize.width);
    final minY = insets.top + _edge;
    final maxY = math.max(minY, size.height - insets.bottom - _edge - childSize.height);
    double x;
    double y;
    final a = anchor;
    if (a != null) {
      final below = a.bottom + _gap;
      final above = a.top - _gap - childSize.height;
      final roomBelow = size.height - insets.bottom - below;
      final roomAbove = a.top - _gap - insets.top;
      y = childSize.height <= roomBelow || roomBelow >= roomAbove ? below : above;
      x = a.center.dx - childSize.width / 2;
    } else {
      x = position!.dx;
      y = position!.dy;
    }
    return Offset(math.min(math.max(x, minX), maxX), math.min(math.max(y, minY), maxY));
  }

  @override
  bool shouldRelayout(_MenuLayout old) =>
      old.anchor != anchor || old.position != position || old.insets != insets || old.width != width;
}

// ------------------------------------------------------------------ the panel

class _MenuPanel extends StatefulWidget {
  const _MenuPanel({required this.entries, required this.onDismiss, required this.onChoose});
  final List<YapMenuEntry> entries;
  final VoidCallback onDismiss;
  final ValueChanged<VoidCallback> onChoose;

  @override
  State<_MenuPanel> createState() => _MenuPanelState();
}

class _MenuPanelState extends State<_MenuPanel> {
  /// Stack of open submenus. Empty: the top list.
  final List<YapMenuSubmenu> _submenuStack = [];
  final ScrollController _scroll = ScrollController();

  // Raw pointer tracking for the distance-based swipe dismissal, so it also sees moves when the
  // scroll view wins the gesture arena.
  int? _pointer;
  Offset? _down;
  bool _downAtRest = true;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  bool _onHardwareKey(KeyEvent event) {
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape && mounted) {
      widget.onDismiss();
      return true;
    }
    return false;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _scroll.dispose();
    super.dispose();
  }

  List<YapMenuEntry> get _shown =>
      _submenuStack.isEmpty ? widget.entries : _submenuStack.last.entries;

  void _onPointerDown(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _down = event.position;
    _downAtRest = !_scroll.hasClients || _scroll.offset <= 0;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    final down = _down;
    if (down == null) return;
    final delta = event.position - down;
    final atRest = !_scroll.hasClients || _scroll.offset <= 0;
    final swipedOut = delta.dx.abs() >= _dismissSwipeX;
    final swipedDown = delta.dy >= _dismissSwipeDown && _downAtRest && atRest;
    if (swipedOut || swipedDown) {
      _pointer = null;
      _down = null;
      widget.onDismiss();
    }
  }

  void _onPointerEnd(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    _down = null;
  }

  void _choose(VoidCallback action) => widget.onChoose(action);

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      widget.onDismiss();
      return KeyEventResult.handled;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown) {
      focus.nextFocus();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      focus.previousFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final shown = _shown;
    var firstAction = true;
    final inSubmenu = _submenuStack.isNotEmpty;
    final rows = <Widget>[
      if (inSubmenu)
        _Row(
          label: MenuStrings.back,
          icon: Icons.chevron_left,
          onTap: () => setState(() {
            if (_submenuStack.isNotEmpty) _submenuStack.removeLast();
          }),
          autofocus: true,
        ),
    ];
    if (inSubmenu) firstAction = false;
    for (final e in shown) {
      switch (e) {
        case YapMenuAction():
          rows.add(
            _Row(
              label: e.label,
              semanticsLabel: e.semanticsLabel,
              icon: e.icon,
              destructive: e.destructive,
              enabled: e.enabled,
              autofocus: firstAction && e.enabled,
              onTap: e.enabled ? () => _choose(e.onTap) : null,
            ),
          );
          if (e.enabled) firstAction = false;
        case YapMenuSubmenu():
          rows.add(
            _Row(
              label: e.label,
              icon: e.icon,
              trailingIcon: Icons.chevron_right,
              autofocus: firstAction,
              onTap: () => setState(() => _submenuStack.add(e)),
            ),
          );
          firstAction = false;
        case YapMenuDivider():
          rows.add(
            Divider(
              height: 1,
              thickness: 1,
              indent: YapSpace.lg + 20 + YapSpace.md,
              endIndent: YapSpace.lg,
              color: c.divider,
            ),
          );
        case YapMenuHeader():
          rows.add(e.child);
        case YapMenuReactions():
          rows.add(YapReactionBar(selected: e.selected, onPick: (emoji) => _choose(() => e.onPick(emoji))));
      }
    }

    return Listener(
      behavior: HitTestBehavior.opaque,
      // A swipe out to either side closes the menu; a downward swipe closes it when the menu is
      // at rest at pointer-down and still at the top. A drag over a scrolled menu stays with the
      // list, and a tap with small jitter belongs to the row under it.
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerEnd,
      onPointerCancel: _onPointerEnd,
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: MenuStrings.routeName,
        child: Focus(
          onKeyEvent: _onKey,
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            // The shadow sits outside the clipped surface, so it is not cut off by it.
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(YapRadius.lg),
                boxShadow: YapElevation.layered(c.brightness),
              ),
              child: Material(
                color: c.brightness == Brightness.dark ? c.surfaceRaised : c.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(YapRadius.lg),
                ),
                clipBehavior: Clip.antiAlias,
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: const EdgeInsets.symmetric(vertical: YapSpace.xs),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: rows,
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

/// One row: at least 44 dp high, a 20 dp icon, a label that wraps to two lines. Focusable when it
/// can be chosen.
class _Row extends StatelessWidget {
  const _Row({
    required this.label,
    required this.icon,
    required this.onTap,
    this.semanticsLabel,
    this.destructive = false,
    this.enabled = true,
    this.trailingIcon,
    this.autofocus = false,
  });

  final String label;
  final String? semanticsLabel;
  final IconData icon;
  final IconData? trailingIcon;
  final VoidCallback? onTap;
  final bool destructive;
  final bool enabled;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final ink = destructive ? c.danger : (enabled ? c.text : c.textMuted);
    return Semantics(
      button: true,
      enabled: enabled,
      label: semanticsLabel ?? label,
      onTap: enabled ? onTap : null,
      excludeSemantics: true,
      child: InkWell(
        autofocus: autofocus,
        canRequestFocus: enabled,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: YapSpace.lg, vertical: YapSpace.xs),
            child: Row(
              children: [
                Icon(icon, size: 20, color: ink),
                const SizedBox(width: YapSpace.md),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: ink),
                  ),
                ),
                if (trailingIcon != null) Icon(trailingIcon, size: 20, color: c.textMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
