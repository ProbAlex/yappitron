import 'package:material_ui/material_ui.dart';

/// Three layout classes. Phones are compact; tablets and desktop are expanded from 840dp.
enum ScreenClass {
  /// Under 600dp. One column; the chat list and a chat are separate screens.
  compact,

  /// 600dp to 839dp. One column, wider margins.
  medium,

  /// 840dp and up. Two panes: chat list beside the open chat.
  expanded;

  static const double mediumMinWidth = 600;
  static const double expandedMinWidth = 840;

  static ScreenClass fromWidth(double width) {
    if (width >= expandedMinWidth) return ScreenClass.expanded;
    if (width >= mediumMinWidth) return ScreenClass.medium;
    return ScreenClass.compact;
  }

  static ScreenClass of(BuildContext context) =>
      fromWidth(MediaQuery.sizeOf(context).width);
}

/// Picks a builder by [ScreenClass]. A missing slot falls back to the next smaller class.
///
///     Adaptive(
///       compact: (_) => ChatListScreen(),
///       expanded: (_) => Row(children: [ChatList(), Expanded(child: Chat())]),
///     )
class Adaptive extends StatelessWidget {
  const Adaptive({
    super.key,
    required this.compact,
    this.medium,
    this.expanded,
  });

  final WidgetBuilder compact;
  final WidgetBuilder? medium;
  final WidgetBuilder? expanded;

  @override
  Widget build(BuildContext context) {
    return switch (ScreenClass.of(context)) {
      ScreenClass.compact => compact(context),
      ScreenClass.medium => (medium ?? compact)(context),
      ScreenClass.expanded => (expanded ?? medium ?? compact)(context),
    };
  }
}
