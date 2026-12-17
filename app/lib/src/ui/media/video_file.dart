// Video files on the device. The platform decides how: a Blob URL on web, a temporary file
// elsewhere. Only the platform files export the same names.
export 'video_file_io.dart' if (dart.library.js_interop) 'video_file_web.dart';
