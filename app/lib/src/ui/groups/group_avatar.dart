import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/widgets.dart';

/// Up to three people as overlapping avatars: a group's picture in the chat list and info.
class GroupAvatar extends StatelessWidget {
  const GroupAvatar({
    super.key,
    required this.names,
    this.size = YapAvatar.medium,
    this.ringColor,
  });

  /// The people to show (the first three are used).
  final List<String> names;
  final double size;

  /// Background cutout ring around each overlapping avatar. Defaults to [YapColors.canvas].
  final Color? ringColor;

  /// Width occupied by [GroupAvatar] for [count] members at [size].
  static double widthFor(int count, double size) {
    final shown = count.clamp(0, 3);
    if (shown <= 1) return size;
    return size + size * 0.6 * (shown - 1);
  }

  @override
  Widget build(BuildContext context) {
    final shown = names.take(3).toList();
    if (shown.length <= 1) {
      return YapAvatar(name: shown.isEmpty ? '?' : shown.first, size: size);
    }
    final step = size * 0.6;
    final width = widthFor(shown.length, size);
    final ring = ringColor ?? context.yap.canvas;
    return SizedBox(
      width: width,
      height: size,
      child: Stack(
        children: [
          // The first person is painted last, so their avatar is never covered.
          for (var i = shown.length - 1; i >= 0; i--)
            Positioned(
              left: i * step,
              child: Container(
                width: size,
                height: size,
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(shape: BoxShape.circle, color: ring),
                child: YapAvatar(name: shown[i], size: size - 4),
              ),
            ),
        ],
      ),
    );
  }
}
