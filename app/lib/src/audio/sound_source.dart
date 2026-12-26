// Platform-appropriate audio source for local PCM WAV tones:
// - Native/VM: BytesSource (no temporary files).
// - Web: Blob URL (allowed by strict `media-src 'self' blob:` CSP; audioplayers'
//   BytesSource emits a `data:` URI which CSP intentionally blocks).
export 'sound_source_stub.dart'
    if (dart.library.js_interop) 'sound_source_web.dart';
