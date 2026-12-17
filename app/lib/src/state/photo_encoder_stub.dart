// Native apps: no browser encoder. Photos keep today's path, and HEIC and similar are refused.

import 'photo_plan.dart';

/// Null: this platform does not convert photos.
PhotoEncoder? get platformPhotoEncoder => null;
