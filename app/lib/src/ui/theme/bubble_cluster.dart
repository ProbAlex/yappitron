import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Where a bubble sits in a run of messages from the same person.
enum BubblePosition {
  /// Alone: its own run.
  single,

  /// The first of a run: round at the top, tight below.
  first,

  /// Inside the run: tight on the sender's side, top and bottom.
  middle,

  /// The last of a run: tight on top, with the tail (tight bottom corner) on the sender's side.
  last;

  /// Whether this bubble ends its run, so it carries the tail.
  bool get hasTail => this == single || this == last;
}

/// Corner radii and gaps for grouped bubbles. Corners on the sender's side (right for you, left
/// for others) are tight where the run continues. The far side stays round. The last bubble of a
/// run, or a single one, has its tight bottom corner as the tail.
abstract final class BubbleCluster {
  static const double round = YapRadius.bubble;
  static const double tight = YapRadius.xs;

  /// The position of a bubble given whether the messages before and after it come from the
  /// same sender.
  static BubblePosition positionFor({
    required bool sameAsPrevious,
    required bool sameAsNext,
  }) {
    if (sameAsPrevious && sameAsNext) return BubblePosition.middle;
    if (sameAsPrevious) return BubblePosition.last;
    if (sameAsNext) return BubblePosition.first;
    return BubblePosition.single;
  }

  /// Corner radii for a bubble. [mine] puts the sender's side on the right.
  static BorderRadius radii({
    required bool mine,
    required BubblePosition position,
  }) {
    // The sender's side is tight wherever the run continues around it. The top is round only
    // when the bubble starts the run.
    final senderTop =
        position == BubblePosition.single || position == BubblePosition.first
        ? round
        : tight;
    if (mine) {
      return BorderRadius.only(
        topLeft: const Radius.circular(round),
        bottomLeft: const Radius.circular(round),
        topRight: Radius.circular(senderTop),
        bottomRight: const Radius.circular(tight),
      );
    }
    return BorderRadius.only(
      topRight: const Radius.circular(round),
      bottomRight: const Radius.circular(round),
      topLeft: Radius.circular(senderTop),
      bottomLeft: const Radius.circular(tight),
    );
  }

  /// Vertical gap above a bubble: a little space at the start of a run, almost none inside it.
  static double gapBefore(BubblePosition position) => switch (position) {
    BubblePosition.single || BubblePosition.first => YapSpace.md,
    _ => YapSpace.xxs,
  };
}
