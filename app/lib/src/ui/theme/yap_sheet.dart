import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Opens a sheet for a task: a bottom sheet on phones, a centred panel on wide screens.
///
/// The sheet rises on a soft spring (see [YapMotion.springLively]); with reduced motion it
/// appears at once. The drag handle comes from the theme on phones.
abstract final class YapSheet {
  /// Width from which the sheet becomes a centred panel.
  static const double wideBreakpoint = 600;

  /// Widest a centred panel grows.
  static const double panelWidth = 520;

  static bool isWide(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= wideBreakpoint;

  static Future<T?> show<T>(
    BuildContext context, {
    required WidgetBuilder builder,
    bool dismissible = true,
    bool dismissKeyboard = true,
  }) {
    if (dismissKeyboard) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    final c = context.yap;
    if (isWide(context)) {
      return showDialog<T>(
        context: context,
        barrierDismissible: dismissible,
        builder: (dialogContext) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: panelWidth),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(YapRadius.sheet),
                boxShadow: YapElevation.layered(c.brightness),
              ),
              child: Material(
                color: c.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(YapRadius.sheet),
                ),
                clipBehavior: Clip.antiAlias,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(YapSpace.xl),
                  child: _SpringIn(child: Builder(builder: builder)),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      isDismissible: dismissible,
      enableDrag: dismissible,
      backgroundColor: c.surface,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: SafeArea(
          top: false,
          child: _SpringIn(child: Builder(builder: builder)),
        ),
      ),
    );
  }
}

/// Rises into place on a spring: a short lift and a fade. Reduced motion jumps to the end.
class _SpringIn extends StatefulWidget {
  const _SpringIn({required this.child});

  final Widget child;

  @override
  State<_SpringIn> createState() => _SpringInState();
}

class _SpringInState extends State<_SpringIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    value: 0,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      YapMotion.spring(context, _c, 1, description: YapMotion.springLively);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        final v = _c.value;
        return Opacity(
          opacity: v.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, (1 - v) * 24),
            child: child,
          ),
        );
      },
    );
  }
}
