import 'dart:typed_data';

// Native apps: there is no browser image element to fall back to.

import 'package:flutter/widgets.dart';

/// Null: no fallback on this platform.
Widget? htmlPhotoFallback({required Uint8List bytes, required bool cover, required VoidCallback onFailed}) => null;
