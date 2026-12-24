import 'dart:typed_data';

// Native apps: the file picker of the plugin is used instead.

/// A file the person chose, with its bytes.
class BrowserPick {
  const BrowserPick(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

bool get browserPickSupported => false;

/// Not used on the native apps.
Future<List<BrowserPick>> pickPhotosInBrowser({required String accept, bool camera = false}) async => const [];
