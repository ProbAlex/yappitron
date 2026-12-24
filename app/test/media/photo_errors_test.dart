// A photo that fails says why, offers Try again, and records a diagnostic. Covers the three load
// failures (network, decrypt, gone) and the decode chain ending in the format message.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/state/attachment_failure.dart';
import 'package:yappitron/src/state/diagnostics.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/media/image_tile.dart';
import 'package:yappitron/src/ui/media/media_host.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/strings/media.dart';

Attachment _photo() =>
    Attachment(id: 'p1', key: Uint8List(32), name: 'photo.jpg', mime: 'image/jpeg', size: 1000, width: 40, height: 30);

Widget _tile(MediaHost host) => MaterialApp(
  theme: yapTheme(Brightness.light),
  home: Scaffold(
    body: Center(
      child: ImageTile(host: host, attachment: _photo(), size: const Size(260, 220)),
    ),
  ),
);

void main() {
  setUp(diagnostics.clear);

  for (final (failure, message, code) in [
    (AttachmentFailure.network, MediaStrings.photoNetworkError, 'photo.load.network'),
    (AttachmentFailure.decrypt, MediaStrings.photoCouldNotDecrypt, 'photo.load.decrypt'),
    (AttachmentFailure.gone, MediaStrings.photoGone, 'photo.load.gone'),
  ]) {
    testWidgets('a photo that fails with $failure says so, and Try again loads it again', (tester) async {
      var calls = 0;
      final host = MediaHost(
        load: (a) async {
          calls++;
          throw AttachmentException(failure, 0, 'raw message that is not shown');
        },
        save: (_, _) async {},
      );
      await tester.pumpWidget(_tile(host));
      await tester.pumpAndSettle();

      expect(find.text(message), findsOneWidget);
      expect(find.text(MediaStrings.tryAgain), findsOneWidget);
      expect(find.text('raw message that is not shown'), findsNothing);
      expect(calls, 1);
      expect(diagnostics.events.any((e) => e.code == code && e.area == 'photo'), isTrue);

      await tester.tap(find.text(MediaStrings.tryAgain));
      await tester.pumpAndSettle();
      expect(calls, 2, reason: 'Try again asks for the photo again');
      expect(find.text(message), findsOneWidget);
    });
  }

  testWidgets('bytes the renderer cannot show end in the format message, with Try again and a diagnostic', (
    tester,
  ) async {
    final host = MediaHost(load: (a) async => Uint8List.fromList(List.filled(64, 7)), save: (_, _) async {});
    await tester.pumpWidget(_tile(host));
    // Decoding runs in the engine: let it finish, then let the retries and their frames run.
    for (var i = 0; i < 20 && find.text(MediaStrings.photoFormatNotShown).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text(MediaStrings.photoFormatNotShown), findsOneWidget);
    expect(find.text(MediaStrings.tryAgain), findsOneWidget);
    expect(diagnostics.events.any((e) => e.code == 'photo.decode.failed'), isTrue);
    // The diagnostic holds no bytes, names or ids.
    expect(diagnostics.asText().contains('photo.jpg'), isFalse);
  });
}
