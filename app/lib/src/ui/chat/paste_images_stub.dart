import '../../state/app_state.dart';

bool get clipboardReadSupported => false;

Future<List<OutgoingFile>> readClipboardImages() async => const [];

void Function() listenForImagePaste(
  bool Function() enabled,
  void Function(Future<List<OutgoingFile>>) onImages,
) => () {};
