import 'dart:js_interop';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:web/web.dart' as web;

/// Wraps PCM WAV bytes in a same-origin `blob:` URL so playback satisfies the
/// strict `media-src 'self' blob:` Content-Security-Policy without `data:` URIs.
class ManagedSoundSource {
  ManagedSoundSource(Uint8List bytes)
      : _url = web.URL.createObjectURL(
          web.Blob(
            <web.BlobPart>[bytes.toJS].toJS,
            web.BlobPropertyBag(type: 'audio/wav'),
          ),
        ) {
    source = UrlSource(_url, mimeType: 'audio/wav');
  }

  final String _url;
  late final Source source;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    web.URL.revokeObjectURL(_url);
  }
}
