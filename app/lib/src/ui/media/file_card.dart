// A file that is not shown inline: an icon for its kind, its name (shortened in the middle to
// fit, so the extension stays visible), its size, and a tap to save it.

import 'package:material_ui/material_ui.dart';

import '../../state/models.dart';
import '../../state/mime.dart';
import '../strings/media.dart';
import 'media_host.dart';
import 'layout.dart';

IconData fileIcon(String name, String mime) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  if (mime.startsWith('image/')) return Icons.image_outlined;
  if (mime.startsWith('video/')) return Icons.movie_outlined;
  if (mime.startsWith('audio/')) return Icons.audiotrack_outlined;
  if (mime == 'application/pdf' || ext == 'pdf') {
    return Icons.picture_as_pdf_outlined;
  }
  if (const {'zip', 'gz', 'tgz', 'tar', '7z', 'rar', 'xz', 'bz2'}.contains(ext)) {
    return Icons.folder_zip_outlined;
  }
  return Icons.insert_drive_file_outlined;
}

class FileCard extends StatelessWidget {
  const FileCard({super.key, required this.host, required this.attachment, required this.width});
  final MediaHost host;
  final Attachment attachment;
  final double width;

  @override
  Widget build(BuildContext context) {
    final a = attachment;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final size = formatBytes(a.size);
    return Semantics(
      button: true,
      label: MediaStrings.fileLabel(a.name, size),
      child: SizedBox(
        width: width,
        child: Material(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => host.save(context, a),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: scheme.outlineVariant),
              ),
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              child: Row(
                children: [
                  Icon(fileIcon(a.name, a.mime), size: 32, color: scheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final style = textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600) ?? const TextStyle();
                        final scaler = MediaQuery.textScalerOf(context);
                        final shown = middleEllipsize(a.name, (s) {
                          final tp = TextPainter(
                            text: TextSpan(text: s, style: style),
                            maxLines: 1,
                            textDirection: Directionality.of(context),
                            textScaler: scaler,
                          )..layout();
                          return tp.width <= constraints.maxWidth;
                        });
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(shown, maxLines: 1, style: style),
                            Text(size, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(Icons.download, size: 20, color: scheme.onSurfaceVariant),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
