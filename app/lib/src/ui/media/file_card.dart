// A file that is not shown inline: a badge for its kind, its name (shortened in the middle to
// fit, so the extension stays visible), its size, and a tap to save it. While the file is being
// downloaded the card says so and shows a spinner; the spinner has no percentage, because the
// download reports none.

import 'package:material_ui/material_ui.dart';

import '../../state/models.dart';
import '../../state/mime.dart';
import '../strings/media.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import 'chrome.dart';
import 'layout.dart';
import 'media_host.dart';

export 'chrome.dart' show fileKindOf, iconForKind;

/// The icon for a file of [name] and [mime]. Kept for the send dialog and other callers.
IconData fileIcon(String name, String mime) => iconForKind(fileKindOf(name, mime));

class FileCard extends StatefulWidget {
  const FileCard({super.key, required this.host, required this.attachment, required this.width});
  final MediaHost host;
  final Attachment attachment;
  final double width;

  @override
  State<FileCard> createState() => _FileCardState();
}

class _FileCardState extends State<FileCard> {
  /// Within the device's size rule the file downloads by itself; larger ones wait for a tap.
  bool get _autoLoads => widget.attachment.size <= widget.host.autoLoad.filesMaxBytes;

  bool _downloaded = false;
  bool _busy = false;
  bool _disposed = false;
  int _loadGen = 0;

  bool get _needsTap => !_autoLoads && !_downloaded;

  @override
  void initState() {
    super.initState();
    _busy = _autoLoads;
    if (_autoLoads) _download();
  }

  @override
  void didUpdateWidget(FileCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.id != widget.attachment.id) {
      _loadGen++;
      _downloaded = false;
      _busy = _autoLoads;
      if (_autoLoads) _download();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// A tap on a file that waits for one.
  void _tapDownload() {
    if (_busy) return;
    setState(() => _busy = true);
    _download();
  }

  /// Downloads the file. [_busy] is already set by the caller (see initState and [_tapDownload]).
  Future<void> _download() async {
    final gen = ++_loadGen;
    final attachment = widget.attachment;
    try {
      await widget.host.load(attachment);
      if (!_disposed && gen == _loadGen) setState(() => _downloaded = true);
    } catch (_) {
      // Left as it is: a tap tries again.
    } finally {
      if (!_disposed && gen == _loadGen) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.attachment;
    final c = context.yap;
    final textTheme = Theme.of(context).textTheme;
    final size = formatBytes(a.size);
    final String detail;
    if (_busy) {
      detail = MediaStrings.fileDownloading(size);
    } else if (_needsTap) {
      detail = MediaStrings.tapToDownload(size);
    } else {
      detail = size;
    }
    final radius = BorderRadius.circular(kCardRadius);
    return SizedBox(
      width: widget.width,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: radius,
          border: Border.all(color: c.divider),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: YapPressable(
            onTap: _needsTap ? _tapDownload : () => widget.host.save(context, a),
            borderRadius: radius,
            padding: const EdgeInsets.symmetric(
              horizontal: YapSpace.md,
              vertical: YapSpace.sm,
            ),
            semanticLabel: MediaStrings.fileLabel(a.name, size),
            child: Row(
              children: [
                FileKindBadge(name: a.name, mime: a.mime),
                const SizedBox(width: YapSpace.md),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final style =
                          textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: c.text) ??
                              TextStyle(color: c.text, fontWeight: FontWeight.w600);
                      final scaler = MediaQuery.textScalerOf(context);
                      final shown = middleEllipsize(a.name, (s) {
                        final tp = TextPainter(
                          text: TextSpan(text: s, style: style),
                          maxLines: 1,
                          textDirection: Directionality.of(context),
                          textScaler: scaler,
                        );
                        try {
                          tp.layout();
                          return tp.width <= constraints.maxWidth;
                        } finally {
                          tp.dispose();
                        }
                      });
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(shown, maxLines: 1, style: style),
                          const SizedBox(height: YapSpace.xxs),
                          Text(
                            detail,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall?.copyWith(color: c.textMuted),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(width: YapSpace.sm),
                if (_busy)
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
                  )
                else
                  Icon(Icons.download_rounded, size: 22, color: c.textMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
