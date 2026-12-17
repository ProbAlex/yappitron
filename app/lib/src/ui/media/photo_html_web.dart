// Web: an <img> element showing the photo from a blob: URL (the app's CSP allows blob images).
// The URL is revoked when the photo leaves the screen. If the browser cannot show the photo either,
// [onFailed] runs.

import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

Widget? htmlPhotoFallback({required Uint8List bytes, required bool cover, required VoidCallback onFailed}) =>
    _HtmlPhoto(bytes: bytes, cover: cover, onFailed: onFailed);

int _nextView = 0;

class _HtmlPhoto extends StatefulWidget {
  const _HtmlPhoto({required this.bytes, required this.cover, required this.onFailed});
  final Uint8List bytes;
  final bool cover;
  final VoidCallback onFailed;

  @override
  State<_HtmlPhoto> createState() => _HtmlPhotoState();
}

class _HtmlPhotoState extends State<_HtmlPhoto> {
  final String _viewType = 'yap-photo-${_nextView++}';
  late final String _url;

  @override
  void initState() {
    super.initState();
    _url = web.URL.createObjectURL(web.Blob([widget.bytes.toJS].toJS));
    final url = _url;
    final cover = widget.cover;
    final onFailed = widget.onFailed;
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (int viewId) {
      final img = web.HTMLImageElement()
        ..src = url
        ..alt = ''
        ..draggable = false;
      img.style
        ..width = '100%'
        ..height = '100%'
        ..objectFit = cover ? 'cover' : 'contain'
        ..display = 'block';
      img.onerror = ((web.Event _) => onFailed()).toJS;
      return img;
    });
  }

  @override
  void dispose() {
    web.URL.revokeObjectURL(_url);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView(viewType: _viewType);
}
