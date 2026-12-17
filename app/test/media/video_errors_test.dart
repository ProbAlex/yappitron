// A video that cannot be downloaded, opened or played says why, and never fails silently. Covers the
// size limit (no download at all), a download that fails (Try again asks again), and a player that
// cannot open the bytes (unsupported, with Save).

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/state/attachment_failure.dart';
import 'package:yappitron/src/state/diagnostics.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/media/media_host.dart';
import 'package:yappitron/src/ui/media/video_card.dart';
import 'package:yappitron/src/ui/strings/media.dart';

Attachment _clip(int size) => Attachment(id: 'v1', key: Uint8List(32), name: 'clip.mp4', mime: 'video/mp4', size: size);

Widget _card(MediaHost host, Attachment a) => MaterialApp(
  theme: yapTheme(Brightness.light),
  home: Scaffold(
    body: Center(
      child: VideoCard(host: host, attachment: a, maxWidth: 300),
    ),
  ),
);

MediaHost _host(Future<Uint8List> Function(Attachment) load, {Future<Uint8List> Function(Attachment)? once}) =>
    MediaHost(load: load, loadTransient: once, save: (_, _) async {});

void main() {
  setUp(diagnostics.clear);

  testWidgets('a video over the size limit is not downloaded: it says so and offers Save', (tester) async {
    var calls = 0;
    final host = _host((a) async {
      calls++;
      return Uint8List(0);
    });
    await tester.pumpWidget(_card(host, _clip(maxInlineVideoBytes + 1)));
    await tester.pumpAndSettle();

    expect(find.text(MediaStrings.videoTooLarge), findsOneWidget);
    expect(find.text(MediaStrings.saveVideo), findsOneWidget);
    expect(find.text(MediaStrings.tryAgain), findsNothing, reason: 'a retry cannot make it smaller');
    expect(calls, 0);
    expect(diagnostics.events.any((e) => e.code == 'video.too.large'), isTrue);
  });

  testWidgets('a download that fails shows the reason, and Try again downloads again', (tester) async {
    var calls = 0;
    final failing = _host((a) async {
      calls++;
      throw AttachmentException(AttachmentFailure.network, 0, 'Cannot reach the server');
    });
    await tester.pumpWidget(_card(failing, _clip(1000)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(MediaStrings.tapToDownload('1000 B')));
    await tester.pumpAndSettle();

    expect(find.text(MediaStrings.videoNetworkError), findsOneWidget);
    expect(find.text(MediaStrings.tryAgain), findsOneWidget);
    expect(find.text(MediaStrings.saveVideo), findsOneWidget);
    expect(calls, 1);
    expect(diagnostics.events.any((e) => e.code == 'video.load.network'), isTrue);

    await tester.tap(find.text(MediaStrings.tryAgain));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text(MediaStrings.videoNetworkError), findsOneWidget);
  });

  testWidgets('a video the player cannot open says so, with Save, and is never silent', (tester) async {
    // The test host has no video player plugin, so opening the bytes fails, as a bad file would.
    final host = _host((a) async => Uint8List.fromList(List.filled(32, 1)));
    await tester.pumpWidget(_card(host, _clip(32)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(MediaStrings.tapToDownload('32 B')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(MediaStrings.playVideo));
    // The spinner while opening never settles, so let time pass instead of settling.
    for (var i = 0; i < 10 && find.text(MediaStrings.videoCouldNotPlay).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }

    expect(find.text(MediaStrings.videoCouldNotPlay), findsOneWidget);
    expect(find.text(MediaStrings.saveVideo), findsOneWidget);
    expect(find.text(MediaStrings.tryAgain), findsOneWidget, reason: 'a playback failure can be tried again');
    expect(diagnostics.events.any((e) => e.code == 'video.unsupported'), isTrue);
  });
}
