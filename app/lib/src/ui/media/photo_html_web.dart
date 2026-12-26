// Web: an <img> element showing the photo from a blob: URL (the app's CSP allows blob images).
// The URL is revoked when the photo leaves the screen. If the browser cannot show the photo either,
// [onFailed] runs.

import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

Widget? htmlPhotoFallback({
  required Uint8List bytes,
  required bool cover,
  required VoidCallback onFailed,
}) => _HtmlPhoto(bytes: bytes, cover: cover, onFailed: onFailed);

const String _viewType = 'yap-photo-html';
bool _registered = false;
int _nextId = 0;

typedef _PhotoConfig = ({String url, bool cover, VoidCallback onFailed});
final Map<int, _PhotoConfig> _configs = {};

void _ensureRegistered() {
  if (_registered) return;
  _registered = true;
  ui_web.platformViewRegistry.registerViewFactory(_viewType, (
    int viewId, {
    Object? params,
  }) {
    final cfg = params is int ? _configs[params] : null;
    final img = web.HTMLImageElement()
      ..alt = ''
      ..draggable = false;
    img.style
      ..width = '100%'
      ..height = '100%'
      ..display = 'block';
    if (cfg != null) {
      img.src = cfg.url;
      img.style.objectFit = cfg.cover ? 'cover' : 'contain';
      img.onerror = ((web.Event _) => cfg.onFailed()).toJS;
    }
    return img;
  });
}

class _HtmlPhoto extends StatefulWidget {
  const _HtmlPhoto({
    required this.bytes,
    required this.cover,
    required this.onFailed,
  });
  final Uint8List bytes;
  final bool cover;
  final VoidCallback onFailed;

  @override
  State<_HtmlPhoto> createState() => _HtmlPhotoState();
}

class _HtmlPhotoState extends State<_HtmlPhoto> {
  late final int _id = _nextId++;
  late final String _url;

  @override
  void initState() {
    super.initState();
    _ensureRegistered();
    _url = web.URL.createObjectURL(web.Blob([widget.bytes.toJS].toJS));
    _configs[_id] = (
      url: _url,
      cover: widget.cover,
      onFailed: widget.onFailed,
    );
  }

  @override
  void dispose() {
    _configs.remove(_id);
    web.URL.revokeObjectURL(_url);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      HtmlElementView(viewType: _viewType, creationParams: _id);
}
