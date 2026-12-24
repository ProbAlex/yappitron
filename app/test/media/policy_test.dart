// What loads by itself and what waits for a tap (device rules), the Markdown switch, and the
// link confirmation switch. The media widgets get these through MediaHost; no core is needed.

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings_device.dart';
import 'package:yappitron/src/ui/attachments.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/media/file_card.dart';
import 'package:yappitron/src/ui/media/image_tile.dart';
import 'package:yappitron/src/ui/media/links.dart';
import 'package:yappitron/src/ui/media/media_host.dart';
import 'package:yappitron/src/ui/media/video_card.dart';

/// A 2 x 2 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGPkOiHHwMDAxMDAwMDAAAALVgD0I4hqmwAAAABJRU5ErkJggg==',
);

Attachment att(String name, String mime, int size, {int? w, int? h}) =>
    Attachment(id: 'id-$name', key: Uint8List(32), name: name, mime: mime, size: size, width: w, height: h);

/// Counts the downloads. Returns the same bytes every time.
class Loads {
  Loads(this.bytes);
  final Uint8List bytes;
  int count = 0;
  Future<Uint8List> call(Attachment a) async {
    count++;
    return bytes;
  }
}

MediaHost host(
  Loads loads, {
  AutoLoadRules rules = const AutoLoadRules(),
  bool renderMarkdown = true,
  bool confirmLinks = true,
}) => MediaHost(
  load: loads.call,
  save: (_, _) async {},
  autoLoad: rules,
  renderMarkdown: renderMarkdown,
  confirmLinks: confirmLinks,
);

Widget page(Widget child) => MaterialApp(
  theme: yapTheme(Brightness.light),
  home: Scaffold(
    body: Padding(
      padding: const EdgeInsets.all(16),
      child: SizedBox(width: 390, child: child),
    ),
  ),
);

Future<void> phone(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(() => tester.view.resetPhysicalSize());
}

const mb = 1024 * 1024;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('photos', () {
    testWidgets('a photo waits for a tap when the photo rule is off, then loads', (tester) async {
      await phone(tester);
      final loads = Loads(_png);
      final a = att('p.png', 'image/png', 4 * mb + 200 * 1024, w: 2, h: 2);
      await tester.pumpWidget(
        page(
          ImageTile(
            host: host(loads, rules: const AutoLoadRules(images: false)),
            attachment: a,
            size: const Size(200, 200),
          ),
        ),
      );
      await tester.pump();
      expect(loads.count, 0, reason: 'nothing is fetched by itself');
      expect(find.text('Tap to download (4.2 MB)'), findsOneWidget);

      await tester.tap(find.text('Tap to download (4.2 MB)'));
      await tester.pump();
      expect(loads.count, 1);
      expect(find.text('Tap to download (4.2 MB)'), findsNothing);
    });

    testWidgets('a photo up to 25 MB loads by itself', (tester) async {
      await phone(tester);
      final small = Loads(_png);
      await tester.pumpWidget(
        page(
          ImageTile(
            host: host(small),
            attachment: att('small.png', 'image/png', 25 * mb, w: 2, h: 2),
            size: const Size(200, 200),
          ),
        ),
      );
      await tester.pump();
      expect(small.count, 1, reason: 'exactly 25 MB is still by itself');
      expect(find.textContaining('Tap to download'), findsNothing);
    });

    testWidgets('a photo over 25 MB waits for a tap, even with the photo rule on', (tester) async {
      await phone(tester);
      final big = Loads(_png);
      await tester.pumpWidget(
        page(
          ImageTile(
            host: host(big),
            attachment: att('big.png', 'image/png', 26 * mb, w: 2, h: 2),
            size: const Size(200, 200),
          ),
        ),
      );
      await tester.pump();
      expect(big.count, 0);
      expect(find.text('Tap to download (26.0 MB)'), findsOneWidget);
    });
  });

  group('videos', () {
    testWidgets('with the video rule off, a video is a tap-to-download card, and playing waits too', (tester) async {
      await phone(tester);
      final loads = Loads(Uint8List(8));
      await tester.pumpWidget(
        page(VideoCard(host: host(loads), attachment: att('clip.mp4', 'video/mp4', 3 * mb), maxWidth: 300)),
      );
      await tester.pump();
      expect(loads.count, 0);
      expect(find.text('Tap to download (3.0 MB)'), findsOneWidget);

      await tester.tap(find.text('Tap to download (3.0 MB)'));
      await tester.pump();
      expect(loads.count, 1);
      expect(find.text('Tap to download (3.0 MB)'), findsNothing);
      expect(find.byTooltip('Play'), findsOneWidget, reason: 'downloaded, and still not played by itself');
    });

    testWidgets('with the video rule on, a video downloads by itself', (tester) async {
      await phone(tester);
      final loads = Loads(Uint8List(8));
      await tester.pumpWidget(
        page(
          VideoCard(
            host: host(loads, rules: const AutoLoadRules(videos: true)),
            attachment: att('clip.mp4', 'video/mp4', 3 * mb),
            maxWidth: 300,
          ),
        ),
      );
      await tester.pump();
      expect(loads.count, 1);
      expect(find.textContaining('Tap to download'), findsNothing);
    });
  });

  group('files', () {
    testWidgets('a file up to 10 MB downloads by itself', (tester) async {
      await phone(tester);
      final small = Loads(Uint8List(8));
      await tester.pumpWidget(
        page(FileCard(host: host(small), attachment: att('notes.zip', 'application/zip', 10 * mb), width: 300)),
      );
      await tester.pump();
      expect(small.count, 1);
      expect(find.textContaining('Tap to download'), findsNothing);
    });

    testWidgets('a larger file shows the tap card, and a tap downloads it', (tester) async {
      await phone(tester);
      final big = Loads(Uint8List(8));
      await tester.pumpWidget(
        page(FileCard(host: host(big), attachment: att('movie.zip', 'application/zip', 11 * mb), width: 300)),
      );
      await tester.pump();
      expect(big.count, 0);
      expect(find.text('Tap to download (11.0 MB)'), findsOneWidget);
      await tester.tap(find.text('Tap to download (11.0 MB)'));
      await tester.pump();
      expect(big.count, 1);
      expect(find.text('11.0 MB'), findsOneWidget, reason: 'after the tap the card shows the size');
    });

    testWidgets('the file size rule can be changed (here: never)', (tester) async {
      await phone(tester);
      final loads = Loads(Uint8List(8));
      await tester.pumpWidget(
        page(
          FileCard(
            host: host(loads, rules: const AutoLoadRules(filesMaxBytes: 0)),
            attachment: att('tiny.txt', 'text/plain', 10),
            width: 300,
          ),
        ),
      );
      await tester.pump();
      expect(loads.count, 0);
      expect(find.text('Tap to download (10 B)'), findsOneWidget);
    });
  });

  group('Markdown switch', () {
    final md = Uint8List.fromList(utf8.encode('# Title\n\nSome *text*.'));

    testWidgets('on: a Markdown file is formatted, so the heading marker is gone', (tester) async {
      await phone(tester);
      await tester.pumpWidget(
        page(
          AttachmentGroup(
            host: host(Loads(md), renderMarkdown: true),
            attachments: [att('notes.md', 'text/markdown', md.length)],
            width: 300,
            mine: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('# Title'), findsNothing);
      expect(find.text('Title'), findsOneWidget);
    });

    testWidgets('off: a Markdown file shows its source as plain text, like a .txt file', (tester) async {
      await phone(tester);
      await tester.pumpWidget(
        page(
          AttachmentGroup(
            host: host(Loads(md), renderMarkdown: false),
            attachments: [att('notes.md', 'text/markdown', md.length)],
            width: 300,
            mine: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('# Title'), findsOneWidget);
      expect(find.textContaining('Some *text*.'), findsOneWidget);
    });
  });

  group('link confirmation', () {
    late List<Uri> launched;
    setUp(() {
      launched = [];
      launchExternal = (url) async {
        launched.add(url);
        return true;
      };
    });
    tearDown(() {
      launchExternal = (url) => throw StateError('not replaced');
    });

    testWidgets('on: opening a link asks first, showing where it goes', (tester) async {
      await phone(tester);
      await tester.pumpWidget(
        page(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => openLink(context, Uri.parse('https://example.com/post')),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Open example.com?'), findsOneWidget);
      expect(launched, isEmpty);
    });

    testWidgets('off: a link opens at once, with no sheet, and only web addresses open', (tester) async {
      await phone(tester);
      await tester.pumpWidget(
        page(
          Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  onPressed: () => openLink(context, Uri.parse('https://example.com/post'), confirm: false),
                  child: const Text('open'),
                ),
                TextButton(
                  onPressed: () => openLink(context, Uri.parse('file:///etc/passwd'), confirm: false),
                  child: const Text('file'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Open example.com?'), findsNothing);
      await tester.tap(find.text('file'));
      await tester.pumpAndSettle();
      expect(launched.map((u) => u.toString()), ['https://example.com/post']);
    });

    testWidgets('a link card follows the same switch', (tester) async {
      await phone(tester);
      final loads = Loads(Uint8List(0));
      await tester.pumpWidget(
        page(
          LinkCard(
            host: host(loads, confirmLinks: false),
            preview: LinkPreview(url: 'https://example.com/post', site: 'example.com', title: 'Post'),
            width: 300,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byType(LinkCard));
      await tester.pumpAndSettle();
      expect(find.text('Open example.com?'), findsNothing);
      expect(launched, hasLength(1));
    });
  });
}
