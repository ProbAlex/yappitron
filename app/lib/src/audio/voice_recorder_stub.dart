// Fallback for a platform with neither dart:io nor dart:js_interop. Recording voice messages is
// not available there.

import 'voice_recorder.dart';

VoiceRecorder createVoiceRecorder() => throw UnsupportedError('Voice messages are not available on this platform.');
