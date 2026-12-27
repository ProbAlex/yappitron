import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/media/document_card.dart';
import 'package:yappitron/src/ui/media/file_card.dart';
import 'package:yappitron/src/ui/media/image_tile.dart';
import 'package:yappitron/src/ui/media/links.dart';
import 'package:yappitron/src/ui/media/media_host.dart';
import 'package:yappitron/src/ui/media/classify.dart';

Attachment att(String name, String mime, int size, {int? w, int? h, String id = 'id'}) =>
    Attachment(id: '$id-$name', key: Uint8List(32), name: name, mime: mime, size: size, width: w, height: h);

MediaHost hostWith(Future<Uint8List> Function(Attachment) load) => MediaHost(load: load, save: (_, _) async {});

/// Lays [child] out at [width] dp, the way a chat bubble column gives it space.
Widget page(Widget child, {double width = 390}) => MaterialApp(
  theme: yapTheme(Brightness.light),
  home: Scaffold(
    body: Padding(
      padding: const EdgeInsets.all(16),
      child: SizedBox(width: width, child: child),
    ),
  ),
);

Future<void> phone(WidgetTester tester, {Size size = const Size(390, 844)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() => tester.view.resetPhysicalSize());
}

void main() {
  testWidgets('a long markdown document scrolls inside a card no taller than 320 dp on a phone', (tester) async {
    await phone(tester);
    final doc = ['# Title', for (var i = 1; i <= 60; i++) '- item number $i'].join('\n');
    final bytes = Uint8List.fromList(utf8.encode(doc));
    await tester.pumpWidget(
      page(
        DocumentCard(
          host: hostWith((_) async => bytes),
          attachment: att('notes.md', 'text/markdown', bytes.length),
          maxWidth: 300,
          markdown: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final pane = find.descendant(of: find.byType(DocumentCard), matching: find.byType(SingleChildScrollView)).first;
    expect(tester.getSize(pane).height, lessThanOrEqualTo(320));
    expect(tester.getSize(pane).height, greaterThan(100));

    final scroll = tester.state<ScrollableState>(find.descendant(of: pane, matching: find.byType(Scrollable)).first);
    expect(scroll.position.pixels, 0);
    expect(scroll.position.maxScrollExtent, greaterThan(0), reason: 'more content than fits');
    await tester.drag(pane, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, greaterThan(0));
  });

  testWidgets('a markdown document with links and an image never fetches the image', (tester) async {
    await phone(tester);
    final doc =
        '# Heading\n\n![remote](https://tracker.example.org/pixel.png)\n\n'
        '[ok](https://example.com) and [bad](javascript:alert(1))\n\n'
        '```\nprint("hi")\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n- [x] done\n- [ ] todo\n';
    final bytes = Uint8List.fromList(utf8.encode(doc));
    await tester.pumpWidget(
      page(
        DocumentCard(
          host: hostWith((_) async => bytes),
          attachment: att('readme.md', 'text/markdown', bytes.length),
          maxWidth: 300,
          markdown: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Heading'), findsOneWidget);
    expect(find.text('print("hi")'), findsOneWidget);
    expect(find.textContaining('Picture from tracker.example.org'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('a short text file gets a short card, a long one gets the maximum', (tester) async {
    await phone(tester);
    final short = Uint8List.fromList(utf8.encode('meet at noon\nbring the plans\n'));
    await tester.pumpWidget(
      page(
        DocumentCard(
          host: hostWith((_) async => short),
          attachment: att('notes.txt', 'text/plain', short.length),
          maxWidth: 300,
          markdown: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pane = find.descendant(of: find.byType(DocumentCard), matching: find.byType(SingleChildScrollView)).first;
    expect(tester.getSize(pane).height, lessThan(120));

    final long = Uint8List.fromList(utf8.encode(List.generate(80, (i) => 'line $i').join('\n')));
    await tester.pumpWidget(
      page(
        DocumentCard(
          host: hostWith((_) async => long),
          attachment: att('log.txt', 'text/plain', long.length),
          maxWidth: 300,
          markdown: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(pane).height, lessThanOrEqualTo(320));
  });

  testWidgets('a text file with a NUL byte is shown as a plain file', (tester) async {
    await phone(tester);
    final bytes = Uint8List.fromList([0x68, 0x69, 0x00, 0x21]);
    await tester.pumpWidget(
      page(
        DocumentCard(
          host: hostWith((_) async => bytes),
          attachment: att('data.txt', 'text/plain', bytes.length),
          maxWidth: 300,
          markdown: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FileCard), findsOneWidget);
  });

  testWidgets('a long text file says it shows only the first part', (tester) async {
    await phone(tester);
    final bytes = Uint8List.fromList(utf8.encode('x' * (kTextPreviewBytes + 100)));
    await tester.pumpWidget(
      page(
        DocumentCard(
          host: hostWith((_) async => bytes),
          attachment: att('log.txt', 'text/plain', bytes.length),
          maxWidth: 300,
          markdown: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Showing the first 200 KB'), findsOneWidget);
  });

  for (var n = 1; n <= 6; n++) {
    testWidgets('a grid of $n photos shows ${n < 4 ? n : 4} tiles${n > 4 ? ' and +${n - 4}' : ''}', (tester) async {
      await phone(tester);
      final images = [for (var i = 0; i < n; i++) att('p$i.png', 'image/png', 100, w: 400, h: 300, id: '$i')];
      // Never completes: the tiles keep their reserved frames and nothing is decoded in the test.
      await tester.pumpWidget(
        page(ImageGroup(host: hostWith((_) => Completer<Uint8List>().future), images: images, maxWidth: 300)),
      );
      await tester.pump();
      expect(find.byType(ImageTile), findsNWidgets(n < 4 ? n : 4));
      if (n > 4) expect(find.text('+${n - 4}'), findsOneWidget);
      if (n <= 4) expect(find.textContaining('+'), findsNothing);
    });
  }

  testWidgets('a link card shows the site, the title (two lines at most) and the description', (tester) async {
    await phone(tester);
    await tester.pumpWidget(
      page(
        LinkCard(
          host: hostWith((_) async => Uint8List(0)),
          preview: LinkPreview(
            url: 'https://example.com/post/1',
            site: 'example.com',
            title: 'A rather long title that goes on and on about the post',
            description: 'Short summary',
          ),
          width: 300,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('example.com'), findsOneWidget);
    expect(find.text('Short summary'), findsOneWidget);
    final title = tester.widget<Text>(find.text('A rather long title that goes on and on about the post'));
    expect(title.maxLines, 2);
    expect(find.byIcon(Icons.public), findsOneWidget);
  });

  testWidgets('tapping a link card asks first, with the real host', (tester) async {
    await phone(tester);
    await tester.pumpWidget(
      page(
        LinkCard(
          host: hostWith((_) async => Uint8List(0)),
          preview: LinkPreview(url: 'https://example.com/post', site: 'example.com', title: 'Post'),
          width: 300,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byType(LinkCard));
    await tester.pumpAndSettle();
    expect(find.text('Open example.com?'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('long-pressing a link card copies the link', (tester) async {
    await phone(tester);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(
      page(
        LinkCard(
          host: hostWith((_) async => Uint8List(0)),
          preview: LinkPreview(url: 'https://example.com/post', site: 'example.com', title: 'Post'),
          width: 300,
        ),
      ),
    );
    await tester.pump();
    await tester.longPress(find.byType(LinkCard));
    await tester.pump();
    expect(copied, 'https://example.com/post');
    expect(find.text('Link copied'), findsOneWidget);
  });

  testWidgets('a file card keeps the extension when its name is cut in the middle', (tester) async {
    await phone(tester, size: const Size(390, 844));
    const name = 'quarterly-financial-report-final-version-2.pdf';
    expect(splitFileNameForDisplay(name), ('quarterly-financial-report-final-version-2', '.pdf'));
    await tester.pumpWidget(
      page(
        FileCard(
          host: hostWith((_) async => Uint8List(0)),
          attachment: att(name, 'application/pdf', 2048),
          width: 260,
        ),
      ),
    );
    await tester.pump();
    final stemFinder = find.text('quarterly-financial-report-final-version-2');
    final extFinder = find.text('.pdf');
    expect(stemFinder, findsOneWidget);
    expect(extFinder, findsOneWidget);
    final stem = tester.widget<Text>(stemFinder);
    expect(stem.maxLines, 1);
    expect(stem.overflow, TextOverflow.ellipsis);
    final cardRect = tester.getRect(find.byType(FileCard));
    final extRect = tester.getRect(extFinder);
    expect(extRect.width, greaterThan(0));
    expect(extRect.right, lessThanOrEqualTo(cardRect.right));
  });
}
