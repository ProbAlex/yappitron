import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/widgets.dart';

/// Up to three people as overlapping initials: a group's picture in the chat list and info.
class GroupAvatar extends StatelessWidget {
  const GroupAvatar({super.key, required this.names, this.size = YapAvatar.medium});

  /// The people to show (the first three are used).
  final List<String> names;
  final double size;

  @override
  Widget build(BuildContext context) {
    final shown = names.take(3).toList();
    if (shown.length <= 1) {
      return YapAvatar(name: shown.isEmpty ? '?' : shown.first, size: size);
    }
    final step = size * 0.6;
    final width = size + step * (shown.length - 1);
    return SizedBox(
      width: width,
      height: size,
      child: Stack(
        children: [
          // The first person is painted last, so their initial is never covered.
          for (var i = shown.length - 1; i >= 0; i--)
            Positioned(
              left: i * step,
              child: Container(
                width: size,
                height: size,
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(shape: BoxShape.circle, color: context.yap.surface),
                child: YapAvatar(name: shown[i], size: size - 4),
              ),
            ),
        ],
      ),
    );
  }
}
