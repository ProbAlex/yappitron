// Web: the decrypted video becomes a Blob, and the player reads it from a blob: URL. The URL is
// revoked when the video is released. The app's CSP allows media from blob: URLs only.

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

/// The browser plays video from a blob URL.
bool get inlineVideoSupported => true;

class StagedVideo {
  StagedVideo._(this.controller, this._url);
  final VideoPlayerController controller;
  final String _url;

  Future<void> release() async {
    await controller.dispose();
    web.URL.revokeObjectURL(_url);
  }
}

/// Makes a Blob of [bytes] and a controller that plays it.
Future<StagedVideo> stageVideo(Uint8List bytes, String name, String mime) async {
  final blob = web.Blob(<web.BlobPart>[bytes.toJS].toJS, web.BlobPropertyBag(type: mime));
  final url = web.URL.createObjectURL(blob);
  return StagedVideo._(VideoPlayerController.networkUrl(Uri.parse(url)), url);
}

/// Not used on the web: the browser plays the video inside the page.
Future<void> openVideoExternally(Uint8List bytes, String name, String mime) async {
  throw UnsupportedError('videos open inside the page on the web');
}
