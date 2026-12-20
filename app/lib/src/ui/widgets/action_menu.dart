// The action menu. A long-press on a target (phones) lifts it over a dimmed, blurred backdrop and
// opens its actions beside it. A right-click (desktop) opens a compact menu at the cursor, and the
// "..." button does the same from the target's side. The keyboard opens it with the Menu key or
// Shift+F10; arrows move, Enter chooses, Escape closes and gives focus back. Screen readers get every
// action as a custom semantics action on the target, and the open menu is a labelled route.
//
// Use [YapMenuTarget] around a row or a message. Use [showYapActionMenu] to open the menu from any
// other place (it is what the target calls).

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart' show kIsWeb;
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

/// Space between the lifted target and the menu.
const double _gap = 8;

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
    final c = context.yap;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: YapSpace.sm, vertical: YapSpace.xs),
      child: Wrap(
        alignment: WrapAlignment.spaceEvenly,
        children: [
          for (final e in emojis)
            Semantics(
              button: true,
              selected: e == selected,
              label: MenuStrings.reactWith(e),
              onTap: () => onPick(e),
              excludeSemantics: true,
              child: InkResponse(
                onTap: () => onPick(e),
                radius: 24,
                customBorder: const CircleBorder(),
                child: Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: e == selected ? c.accentSoft : null),
                  child: Text(e, style: const TextStyle(fontSize: 22)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Opens the menu for [entries]. Give [lifted] (phones: the target is lifted and the rest is dimmed
/// and blurred) and [anchor], the target's rect on screen. Without [lifted] the menu is compact, with
/// no backdrop: it sits below [anchor], or at [position] when that is given (a right-click, at the
/// cursor). Completes when the menu closes; the chosen action runs after it closes.
Future<void> showYapActionMenu(
  BuildContext context, {
  required List<YapMenuEntry> entries,
  Rect? anchor,
  Offset? position,
  Widget? lifted,
}) async {
  assert(anchor != null || position != null, 'Give an anchor or a position.');
  final reduced = YapMotion.reduced(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  // Focus goes back to whatever had it, once the menu is gone.
  final before = FocusManager.instance.primaryFocus;
  final chosen = await navigator.push<VoidCallback>(
    PageRouteBuilder<VoidCallback>(
      opaque: false,
      barrierDismissible: true,
      settings: const RouteSettings(name: MenuStrings.routeName),
      transitionDuration: reduced ? YapMotion.fast : YapMotion.medium,
      reverseTransitionDuration: YapMotion.fast,
      pageBuilder: (routeContext, animation, _) => _MenuOverlay(
        entries: entries,
        anchor: anchor,
        position: position,
        lifted: lifted,
        animation: animation,
        reduced: reduced,
      ),
    ),
  );
  if (before != null && before.context != null) before.requestFocus();
  chosen?.call();
}

/// Wraps a [child] so that a long-press (phones), a right-click (desktop) or the Menu key or
/// Shift+F10 (keyboard) opens [entries]. Screen readers get the same actions as custom semantics
/// actions. [showMoreButton] adds a "..." button beside the child, shown on hover.
class YapMenuTarget extends StatefulWidget {
  const YapMenuTarget({
    super.key,
    required this.child,
    required this.entries,
    this.lifted,
    this.showMoreButton = false,
    this.moreLabel,
  });

  final Widget child;

  /// The menu's entries, read when the menu opens.
  final List<YapMenuEntry> entries;

  /// What is shown lifted over the backdrop. Defaults to [child].
  final Widget? lifted;

  /// A "..." button beside the child (desktop). Its tooltip is [moreLabel].
  final bool showMoreButton;
  final String? moreLabel;

  @override
  State<YapMenuTarget> createState() => _YapMenuTargetState();
}

class _YapMenuTargetState extends State<YapMenuTarget> {
  bool _hovered = false;
  bool _moreFocused = false;

  @override
  void dispose() {
    // A target that goes away while the pointer is on it gets no exit event: give the browser its menu back.
    if (_hovered && kIsWeb) BrowserContextMenu.enableContextMenu();
    super.dispose();
  }

  /// The rows a screen reader can use without a long-press.
  List<YapMenuAction> get _actions => [
    for (final e in _flatten(widget.entries))
      if (e.enabled) e,
  ];

  /// Opens the menu. [position] (a cursor) makes it compact at that point; otherwise it is anchored
  /// to this target's rect, and [lift] lifts the target over the backdrop.
  Future<void> _open({Offset? position, bool lift = false}) async {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    if (_actions.isEmpty) return;
    await showYapActionMenu(
      context,
      entries: widget.entries,
      anchor: position == null ? rect : null,
      position: position,
      lifted: lift ? (widget.lifted ?? widget.child) : null,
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
    final actions = _actions;
    Widget body = widget.child;

    body = Semantics(
      container: true,
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        for (final a in actions) CustomSemanticsAction(label: a.semanticsLabel ?? a.label): a.onTap,
      },
      child: body,
    );

    body = RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(duration: yapLongPressDelay),
          (recognizer) {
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
        if (secondary && actions.isNotEmpty) _open(position: event.position);
      },
      child: body,
    );

    body = Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKey, child: body);

    if (widget.showMoreButton) {
      final c = context.yap;
      final visible = _hovered || _moreFocused;
      body = Row(
        children: [
          Expanded(child: body),
          AnimatedOpacity(
            opacity: visible ? 1 : 0,
            duration: YapMotion.duration(context, YapMotion.fast),
            child: Focus(
              onFocusChange: (f) => setState(() => _moreFocused = f),
              child: IconButton(
                tooltip: widget.moreLabel ?? MenuStrings.moreActions,
                icon: Icon(Icons.more_horiz, color: c.textMuted),
                onPressed: actions.isEmpty ? null : () => _open(),
              ),
            ),
          ),
        ],
      );
    }

    return MouseRegion(
      onEnter: (_) {
        setState(() => _hovered = true);
        // On the web the browser's own menu would open on top of ours.
        if (kIsWeb) BrowserContextMenu.disableContextMenu();
      },
      onExit: (_) {
        setState(() => _hovered = false);
        if (kIsWeb) BrowserContextMenu.enableContextMenu();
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

class _MenuOverlay extends StatelessWidget {
  const _MenuOverlay({
    required this.entries,
    required this.animation,
    required this.reduced,
    this.anchor,
    this.position,
    this.lifted,
  });

  final List<YapMenuEntry> entries;
  final Rect? anchor;
  final Offset? position;
  final Widget? lifted;
  final Animation<double> animation;
  final bool reduced;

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

    final panel = _MenuPanel(entries: entries, onDismiss: () => Navigator.of(context).pop());
    final menuLayer = CustomSingleChildLayout(
      delegate: _MenuLayout(anchor: anchor, position: position, insets: insets, width: width),
      child: _Entrance(animation: animation, reduced: reduced, child: panel),
    );

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).pop(),
              child: _Backdrop(animation: animation, lift: lift, blur: blur, scrim: c.scrim),
            ),
          ),
          if (lift)
            Positioned.fromRect(
              rect: anchor!,
              child: AnimatedBuilder(
                animation: animation,
                builder: (context, child) {
                  final t = reduced ? 0.0 : Curves.easeOut.transform(animation.value);
                  return Transform.scale(
                    scale: 1 + 0.03 * t,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(YapRadius.md),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF000000).withValues(alpha: 0.28 * t),
                            blurRadius: 24,
                            spreadRadius: -2,
                            offset: Offset(0, 10 * t),
                          ),
                        ],
                      ),
                      child: child,
                    ),
                  );
                },
                // The lifted copy is for looking at; the backdrop beneath takes the taps that close the menu.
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
          menuLayer,
        ],
      ),
    );
  }
}

/// The dim (and, when allowed, blur) behind a lifted target. A compact menu has none.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.animation, required this.lift, required this.blur, required this.scrim});
  final Animation<double> animation;
  final bool lift;
  final bool blur;
  final Color scrim;

  @override
  Widget build(BuildContext context) {
    if (!lift) return const SizedBox.expand();
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final t = animation.value;
        final dim = ColoredBox(color: scrim.withValues(alpha: scrim.a * t));
        if (!blur) return dim;
        return BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 10 * t, sigmaY: 10 * t),
          child: dim,
        );
      },
    );
  }
}

/// Spring scale-in of the menu from its centre, and a plain fade under reduce-motion.
class _Entrance extends StatelessWidget {
  const _Entrance({required this.animation, required this.reduced, required this.child});
  final Animation<double> animation;
  final bool reduced;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final fade = FadeTransition(opacity: animation, child: child);
    if (reduced) return fade;
    return FadeTransition(
      opacity: animation,
      child: ScaleTransition(
        scale: CurvedAnimation(parent: animation, curve: Curves.easeOutBack),
        child: child,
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
  const _MenuPanel({required this.entries, required this.onDismiss});
  final List<YapMenuEntry> entries;
  final VoidCallback onDismiss;

  @override
  State<_MenuPanel> createState() => _MenuPanelState();
}

class _MenuPanelState extends State<_MenuPanel> {
  /// The submenu on screen, and its title. Null: the top list.
  YapMenuSubmenu? _submenu;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  bool _onHardwareKey(KeyEvent event) {
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape &&
        mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      widget.onDismiss();
      return true;
    }
    return false;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    super.dispose();
  }

  List<YapMenuEntry> get _shown => _submenu?.entries ?? widget.entries;

  void _choose(VoidCallback action) => Navigator.of(context).pop(action);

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
    final rows = <Widget>[
      if (_submenu != null)
        _Row(
          label: MenuStrings.back,
          icon: Icons.chevron_left,
          onTap: () => setState(() => _submenu = null),
          autofocus: true,
        ),
    ];
    if (_submenu != null) firstAction = false;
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
              onTap: () => setState(() => _submenu = e),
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

    return GestureDetector(
      // A quick swipe down closes the menu.
      onVerticalDragEnd: (d) {
        if (d.primaryVelocity != null && d.primaryVelocity! > 300) widget.onDismiss();
      },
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
                color: c.surfaceRaised,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(YapRadius.lg),
                  // A hairline: width 0 is one device pixel.
                  side: BorderSide(color: c.border, width: 0),
                ),
                clipBehavior: Clip.antiAlias,
                child: SingleChildScrollView(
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

/// One row: 44 dp high, a 20 dp icon, a 15 sp label. Focusable when it can be chosen.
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
      excludeSemantics: true,
      child: InkWell(
        autofocus: autofocus,
        canRequestFocus: enabled,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: YapSpace.lg),
            child: Row(
              children: [
                Icon(icon, size: 20, color: ink),
                const SizedBox(width: YapSpace.md),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontSize: 15, color: ink),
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
