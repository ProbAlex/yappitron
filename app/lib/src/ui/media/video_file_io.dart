// Native platforms: the decrypted video is written to a temporary folder and played from there.
// Temporary files are deleted when the video is released. On Linux and Windows the video_player
// plugin has no implementation, so the file is handed to the system player instead and stays in
// the temporary folder until the system clears it.

import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

/// Whether video_player can play inside the app on this platform.
bool get inlineVideoSupported =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.macOS;

/// Whether the platform's player can play this type. The native player plays what it is given.
bool canPlayVideo(String mime) => true;

/// A decrypted video on disk, with the controller that plays it.
class StagedVideo {
  StagedVideo._(this.controller, this._folder);
  final VideoPlayerController controller;
  final Directory _folder;

  /// Nothing to set on the native player (the web sets attributes on its <video> element).
  void prepareElement() {}

  /// Stops playback and deletes the temporary copy.
  Future<void> release() async {
    await controller.dispose();
    try {
      await _folder.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  }
}

/// The name a file is stored under: its last path part only. Names come from other people's
/// messages, so separators and control characters are replaced.
String safeFileName(String name) {
  final base = name.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'[\x00-\x1f]'), '_').trim();
  return base.isEmpty || base == '.' || base == '..' ? 'video' : base;
}

Future<Directory> _newFolder() async {
  final root = await getTemporaryDirectory();
  final id = '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}';
  final folder = Directory('${root.path}/yap-media/$id');
  await folder.create(recursive: true);
  return folder;
}

/// Writes [bytes] to a temporary file and returns a controller that plays it.
Future<StagedVideo> stageVideo(Uint8List bytes, String name, String mime) async {
  final folder = await _newFolder();
  final file = File('${folder.path}/${safeFileName(name)}');
  try {
    await file.writeAsBytes(bytes, flush: true);
    final controller = VideoPlayerController.file(file);
    return StagedVideo._(controller, folder);
  } catch (_) {
    await folder.delete(recursive: true).catchError((Object _) => folder);
    rethrow;
  }
}

/// Writes [bytes] to a temporary file and opens it in the system's video player.
Future<void> openVideoExternally(Uint8List bytes, String name, String mime) async {
  final folder = await _newFolder();
  final file = File('${folder.path}/${safeFileName(name)}');
  await file.writeAsBytes(bytes, flush: true);
  await launchUrl(Uri.file(file.path), mode: LaunchMode.externalApplication);
}
