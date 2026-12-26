// Visual building blocks shared by the media cards: the radius of media, the glass that sits over
// a picture (play button, duration chip, viewer bar), the tinted badge for a file's kind, and the
// file kinds themselves. Looks only: no state, no loading.

import 'dart:ui' show FontFeature, ImageFilter;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../theme/glass_bar.dart';
import '../theme/theme.dart';

/// Corner radius of photos, videos and their frames, in dp.
const double kMediaRadius = 18;

/// Corner radius of file, document and link cards, in dp.
const double kCardRadius = 16;

/// Ink colour for things drawn over pictures: the viewer, glass chips and buttons. Always the dark
/// ink, whatever the theme, because it sits over photos.
Color get inkColor => YapColors.dark.canvas;

/// A translucent ink surface that blurs what is behind it (glass). Falls back to a solid ink tint
/// when the blur is off or the platform asks for more contrast (see [GlassBar.blurAllowed]).
class InkGlass extends StatelessWidget {
  const InkGlass({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(999)),
    this.opacity = 0.55,
    this.blur = 14,
    this.padding,
  });

  final Widget child;
  final BorderRadius borderRadius;

  /// Strength of the ink tint, 0 to 1.
  final double opacity;
  final double blur;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);
    // Skip BackdropFilter on the web to avoid expensive CanvasKit blur passes inside scrolling
    // chat lists and over <video> elements; fall back to a translucent dark surface instead.
    final allowed = !kIsWeb && GlassBar.blurAllowed(context);
    final alpha = allowed
        ? opacity
        : (kIsWeb && !highContrast ? 0.78 : 0.9);
    final body = DecoratedBox(
      decoration: BoxDecoration(color: inkColor.withValues(alpha: alpha)),
      child: Padding(padding: padding ?? EdgeInsets.zero, child: child),
    );
    return ClipRRect(
      borderRadius: borderRadius,
      child: allowed
          ? BackdropFilter(
              filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
              child: body,
            )
          : body,
    );
  }
}

/// Text on a picture: a duration, a size, a count. Small, round, legible on any photo.
class MediaChip extends StatelessWidget {
  const MediaChip({super.key, required this.label, this.icon});
  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(
      color: YapColors.dark.text,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return InkGlass(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 13, color: YapColors.dark.text), const SizedBox(width: 3)],
          Flexible(
            child: Text(label, style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }
}

/// The kinds of file the cards tell apart. Chosen from the name's extension first, then the MIME
/// type. Only decides the icon and its tint; nothing about how a file is opened.
enum FileKind { pdf, document, sheet, archive, audio, video, image, generic }

const _documentExts = {'doc', 'docx', 'odt', 'rtf', 'pages', 'tex'};
const _sheetExts = {'xls', 'xlsx', 'ods', 'numbers', 'csv', 'tsv'};
const _archiveExts = {'zip', 'gz', 'tgz', 'tar', '7z', 'rar', 'xz', 'bz2'};

FileKind fileKindOf(String name, String mime) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  if (mime == 'application/pdf' || ext == 'pdf') return FileKind.pdf;
  if (_documentExts.contains(ext)) return FileKind.document;
  if (_sheetExts.contains(ext)) return FileKind.sheet;
  if (_archiveExts.contains(ext)) return FileKind.archive;
  if (mime.startsWith('image/')) return FileKind.image;
  if (mime.startsWith('video/')) return FileKind.video;
  if (mime.startsWith('audio/')) return FileKind.audio;
  return FileKind.generic;
}

IconData iconForKind(FileKind kind) => switch (kind) {
  FileKind.pdf => Icons.picture_as_pdf_outlined,
  FileKind.document => Icons.description_outlined,
  FileKind.sheet => Icons.table_chart_outlined,
  FileKind.archive => Icons.folder_zip_outlined,
  FileKind.audio => Icons.audiotrack_outlined,
  FileKind.video => Icons.movie_outlined,
  FileKind.image => Icons.image_outlined,
  FileKind.generic => Icons.insert_drive_file_outlined,
};

/// The colour of a kind's badge. PDFs and sheets keep their usual colours; the rest use the accent.
Color tintForKind(FileKind kind, YapColors c) => switch (kind) {
  FileKind.pdf => c.danger,
  FileKind.sheet => c.success,
  _ => c.accent,
};

/// A rounded square with the icon for a file's kind, tinted softly. [size] is the square's side.
class FileKindBadge extends StatelessWidget {
  const FileKindBadge({super.key, required this.name, required this.mime, this.size = 40});
  final String name;
  final String mime;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final kind = fileKindOf(name, mime);
    final tint = tintForKind(kind, c);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: tint.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(size * 0.3)),
        child: Icon(iconForKind(kind), size: size * 0.5, color: tint),
      ),
    );
  }
}

/// A soft frame for media that is not shown yet: a surface tone with a hairline, no shadow.
class MediaFrame extends StatelessWidget {
  const MediaFrame({super.key, required this.child, this.radius = kMediaRadius});
  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    return DecoratedBox(
      decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(radius)),
      child: child,
    );
  }
}
