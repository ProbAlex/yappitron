// Native and test builds: there is no image clipboard to write to, so Copy is hidden.

import 'dart:typed_data';

/// Whether this platform can put an image on the clipboard.
bool get imageCopySupported => false;

/// Puts [bytes] (of [mime]) on the clipboard as a PNG. Returns false when it could not.
Future<bool> copyImage(Uint8List bytes, String mime) async => false;
