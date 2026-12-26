import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

class ManagedSoundSource {
  ManagedSoundSource(Uint8List bytes)
      : source = BytesSource(bytes, mimeType: 'audio/wav');

  final Source source;

  void dispose() {}
}
