// Size and position maths for media in a chat column. Pure Dart, so it is unit tested.

import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

/// Widest a single image, card or video may be, whatever the chat column is.
const double kMaxMediaWidth = 420;

/// Media takes at most this share of the chat column.
const double kMediaColumnFraction = 0.75;

/// Tall images stop growing here; the width shrinks instead of the picture being cropped.
const double kMaxMediaHeight = 520;

/// Used when a picture's size is unknown (older messages, or a platform that cannot decode it).
const double kFallbackImageRatio = 4 / 3;

/// Videos carry no stored size, so their frame is reserved at the usual widescreen ratio.
const double kVideoRatio = 16 / 9;

/// Link cards use the same 1.91:1 frame as most link previews.
const double kLinkImageRatio = 1.91;

/// Gap between the tiles of a grid, in dp.
const double kGridGap = 2;

/// Grids are a little shorter than they are wide.
const double kGridRatio = 4 / 3;

/// The most tiles a grid shows; the last one carries a "+N" count when there are more.
const int kMaxGridTiles = 4;

/// The widest media may be in a column of [columnWidth] dp.
double mediaMaxWidth(double columnWidth) => math.min(columnWidth * kMediaColumnFraction, kMaxMediaWidth);

/// Width over height. Falls back to 4:3 when either side is missing or zero.
double imageRatio(int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) {
    return kFallbackImageRatio;
  }
  return width / height;
}

/// The box a single image occupies, known before its bytes arrive so the list does not jump.
/// It is never wider than the picture's own width (no upscaling) and never taller than
/// [kMaxMediaHeight].
Size singleImageBox({required double maxWidth, int? width, int? height}) {
  final natural = width != null && width > 0 && width < maxWidth ? width.toDouble() : maxWidth;
  return boxForRatio(natural, imageRatio(width, height));
}

/// A box of the given width/height [ratio], no wider than [maxWidth] and no taller than
/// [kMaxMediaHeight] (the width gives way first).
Size boxForRatio(double maxWidth, double ratio) {
  var w = maxWidth;
  var h = w / ratio;
  if (h > kMaxMediaHeight) {
    h = kMaxMediaHeight;
    w = h * ratio;
  }
  return Size(w, h);
}

/// The box a grid of several images occupies.
Size gridBox(double maxWidth) => Size(maxWidth, maxWidth / kGridRatio);

/// One tile of a grid: where it sits inside the grid box, and which picture it shows.
class GridTile {
  const GridTile(this.rect, this.index, {this.overflow = 0});

  /// Position inside the grid box, in dp.
  final Rect rect;

  /// Index into the message's images.
  final int index;

  /// On the last visible tile of a grid with more pictures than tiles: how many are hidden.
  final int overflow;

  @override
  String toString() => 'GridTile($rect, $index, +$overflow)';
}

/// Tiles for [count] images inside [box]:
/// - 2: side by side, equal.
/// - 3: one large tile on the left, two stacked on the right.
/// - 4 or more: a 2x2 grid; with more than four, the fourth tile shows "+N".
List<GridTile> gridTiles(int count, Size box, {double gap = kGridGap}) {
  if (count <= 0) return const [];
  final w = box.width, h = box.height;
  switch (count) {
    case 1:
      return [GridTile(Rect.fromLTWH(0, 0, w, h), 0)];
    case 2:
      final cw = (w - gap) / 2;
      return [GridTile(Rect.fromLTWH(0, 0, cw, h), 0), GridTile(Rect.fromLTWH(cw + gap, 0, w - cw - gap, h), 1)];
    case 3:
      final big = (w - gap) * 0.6;
      final small = w - big - gap;
      final ch = (h - gap) / 2;
      return [
        GridTile(Rect.fromLTWH(0, 0, big, h), 0),
        GridTile(Rect.fromLTWH(big + gap, 0, small, ch), 1),
        GridTile(Rect.fromLTWH(big + gap, ch + gap, small, h - ch - gap), 2),
      ];
    default:
      final cw = (w - gap) / 2, ch = (h - gap) / 2;
      final shown = math.min(count, kMaxGridTiles);
      final hidden = count - shown;
      return [
        for (var i = 0; i < shown; i++)
          GridTile(Rect.fromLTWH((i % 2) * (cw + gap), (i ~/ 2) * (ch + gap), cw, ch), i, overflow: i == shown - 1 ? hidden : 0),
      ];
  }
}

/// Shortens [s] in the middle until [fits] accepts it, keeping the start and the end (the file
/// extension is at the end, so it stays visible). Returns [s] unchanged when it already fits.
String middleEllipsize(String s, bool Function(String) fits, {String ellipsis = '…'}) {
  if (fits(s)) return s;
  var lo = 0, hi = s.length; // number of characters kept; lo always fits (or is 0)
  String build(int keep) {
    if (keep <= 0) return ellipsis;
    final head = (keep + 1) ~/ 2, tail = keep ~/ 2;
    return '${s.substring(0, head)}$ellipsis${s.substring(s.length - tail)}';
  }

  while (lo < hi) {
    final mid = (lo + hi + 1) ~/ 2;
    if (fits(build(mid))) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return build(lo);
}
