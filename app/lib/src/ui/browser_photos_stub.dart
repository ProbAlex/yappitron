import 'dart:typed_data';

// Native apps: the file picker of the plugin is used instead.

/// A file the person chose, with its bytes and browser-reported MIME type.
class BrowserPick {
  const BrowserPick(this.name, this.bytes, {this.mime = ''});
  final String name;
  final Uint8List bytes;
  final String mime;
}

bool get browserPickSupported => false;

/// Not used on the native apps.
Future<List<BrowserPick>> pickPhotosInBrowser({
  required String accept,
  bool capture = false,
  bool multiple = true,
}) async => const [];
