// Fallback for a platform with neither dart:io nor dart:js_interop. Recording and playing voice
// messages are not available there.

import 'voice_player.dart';

VoicePlayer createVoicePlayer() => throw UnsupportedError('Voice messages are not available on this platform.');
