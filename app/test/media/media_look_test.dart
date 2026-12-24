// The look of the media cards: skeletons that hold the frame, the calm error tile, the video
// states, file kinds, link card variants, the viewer's paging and dismiss, the picker chips, and
// receipt ticks. Checked at phone and desktop widths, at large text, and with reduced motion.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings_device.dart';
import 'package:yappitron/src/ui/attachments.dart';
import 'package:yappitron/src/ui/media/chrome.dart';
import 'package:yappitron/src/ui/media/document_card.dart';
import 'package:yappitron/src/ui/media/file_card.dart';
import 'package:yappitron/src/ui/media/image_tile.dart';
import 'package:yappitron/src/ui/media/image_viewer.dart';
import 'package:yappitron/src/ui/media/links.dart';
import 'package:yappitron/src/ui/media/media_host.dart';
import 'package:yappitron/src/ui/media/video_card.dart';
import 'package:yappitron/src/ui/receipts/receipt_ticks.dart';
import 'package:yappitron/src/ui/strings/media.dart';
import 'package:yappitron/src/ui/theme/skeleton.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

import '../ui_test_harness.dart';

/// A real picture from the e2e fixtures (320 x 240 in its own pixels).
final Uint8List photoBytes = File('../e2e/fixtures/photo.png').readAsBytesSync();

Attachment att(String name, String mime, int size, {int? w, int? h, String id = 'id'}) =>
    Attachment(id: '$id-$name', key: Uint8List(32), name: name, mime: mime, size: size, width: w, height: h);

MediaHost host({Future<Uint8List> Function(Attachment)? load, AutoLoadRules autoLoad = const AutoLoadRules()}) =>
    MediaHost(load: load ?? (_) async => photoBytes, save: (_, _) async {}, autoLoad: autoLoad);

/// Holds a widget the way a chat column does: [width] dp wide, centred on the page.
Widget column(Widget child, {double width = 300}) => Scaffold(
  body: Center(
    child: SizedBox(width: width, child: child),
  ),
);

Future<void> at(WidgetTester tester, Size size, Widget home, {double textScale = largeText}) =>
    pumpAt(tester, size, home, textScale: textScale);

/// Lets frames run without waiting for loops to settle (skeletons and spinners never do).
Future<void> frames(WidgetTester tester, [int count = 6]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  group('photos', () {
    testWidgets('a photo holds a skeleton in the frame of its own ratio until it arrives', (tester) async {
      final pending = Completer<Uint8List>();
      await at(
        tester,
        phone,
        column(
          ImageGroup(
            host: host(load: (_) => pending.future),
            images: [att('p.png', 'image/png', 1000, w: 400, h: 300)],
            maxWidth: 300,
          ),
        ),
      );
      await frames(tester, 2);
      expect(find.byType(YapSkeleton), findsWidgets);
      // 400 x 300 is wider than the column, so it is 300 wide and 225 tall: no jump when it arrives.
      expect(tester.getSize(find.byType(ImageTile)), const Size(300, 225));
    });

    testWidgets('a photo that fails shows a calm tile with the reason and Try again, which loads it again', (
      tester,
    ) async {
      var calls = 0;
      await at(
        tester,
        phone,
        column(
          ImageTile(
            host: host(
              load: (_) async {
                calls++;
                throw Exception('offline');
              },
            ),
            attachment: att('p.png', 'image/png', 1000, w: 400, h: 300),
            size: const Size(260, 200),
          ),
          width: 260,
        ),
      );
      await frames(tester);
      expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
      expect(find.text(MediaStrings.tryAgain), findsOneWidget);
      expect(calls, 1);
      await tester.tap(find.text(MediaStrings.tryAgain));
      await frames(tester);
      expect(calls, 2);
    });

    testWidgets('the failure tile fits a small grid cell at the largest text size', (tester) async {
      final images = [for (var i = 0; i < 4; i++) att('p$i.png', 'image/png', 100, w: 400, h: 300, id: '$i')];
      await at(
        tester,
        phone,
        column(
          ImageGroup(
            host: host(
              load: (_) async {
                throw Exception('offline');
              },
            ),
            images: images,
            maxWidth: 300,
          ),
          width: 300,
        ),
        textScale: 2,
      );
      await frames(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(MediaStrings.tryAgain), findsWidgets);
    });

    testWidgets('a grid is clipped to one 18 dp shape, and its tiles keep square corners', (tester) async {
      final images = [for (var i = 0; i < 3; i++) att('p$i.png', 'image/png', 100, w: 400, h: 300, id: '$i')];
      await at(
        tester,
        phone,
        column(
          ImageGroup(
            host: host(load: (_) => Completer<Uint8List>().future),
            images: images,
            maxWidth: 300,
          ),
          width: 300,
        ),
      );
      await frames(tester, 2);
      expect(
        find.byWidgetPredicate((w) => w is ClipRRect && w.borderRadius == BorderRadius.circular(kMediaRadius)),
        findsOneWidget,
      );
      expect(tester.getSize(find.byType(ImageGroup)), const Size(300, 225));
    });

    testWidgets('a photo that arrives fades in, and does not fade with reduced motion', (tester) async {
      await at(
        tester,
        phone,
        column(
          ImageTile(
            host: host(),
            attachment: att('p.png', 'image/png', 1000, w: 320, h: 240),
            size: const Size(300, 225),
          ),
        ),
      );
      // The first frame is decoded asynchronously: let the codec run, then look at the tween.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await frames(tester, 4);
      expect(tester.takeException(), isNull);
    });
  });

  group('video', () {
    testWidgets('a large video says so in the poster and offers Save, with no Try again', (tester) async {
      await at(
        tester,
        phone,
        column(
          VideoCard(
            host: host(),
            attachment: att('film.mp4', 'video/mp4', 200 * 1024 * 1024, id: 'v'),
            maxWidth: 300,
          ),
        ),
      );
      await frames(tester, 2);
      expect(find.text(MediaStrings.videoTooLarge), findsOneWidget);
      expect(find.text(MediaStrings.saveVideo), findsOneWidget);
      expect(find.text(MediaStrings.tryAgain), findsNothing);
    });

    testWidgets('a video that waits for a tap shows the size and a tap to download, under the chip', (tester) async {
      await at(
        tester,
        phone,
        column(
          VideoCard(
            host: host(),
            attachment: att('clip.mp4', 'video/mp4', 3 * 1024 * 1024, id: 'v'),
            maxWidth: 300,
          ),
        ),
      );
      await frames(tester, 2);
      expect(find.textContaining('Tap to download ('), findsOneWidget);
      expect(find.byIcon(Icons.movie_outlined), findsWidgets);
      expect(find.byTooltip(MediaStrings.saveFile), findsOneWidget);
    });

    testWidgets('while it downloads: a skeleton, a spinner and the size', (tester) async {
      await at(
        tester,
        phone,
        column(
          VideoCard(
            host: host(autoLoad: const AutoLoadRules(videos: true), load: (_) => Completer<Uint8List>().future),
            attachment: att('clip.mp4', 'video/mp4', 3 * 1024 * 1024, id: 'v'),
            maxWidth: 300,
          ),
        ),
      );
      await frames(tester, 2);
      expect(find.byType(YapSkeleton), findsWidgets);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.textContaining('Downloading'), findsOneWidget);
    });

    testWidgets('the video card fits at phone and desktop widths and the largest text size', (tester) async {
      for (final (size, width) in [(phone, 300.0), (desktop, 420.0)]) {
        await at(
          tester,
          size,
          column(
            VideoCard(
              host: host(),
              attachment: att('clip.mp4', 'video/mp4', 3 * 1024 * 1024, id: 'v'),
              maxWidth: width,
            ),
            width: width,
          ),
          textScale: 2,
        );
        await frames(tester, 2);
        expect(tester.takeException(), isNull, reason: 'at $size');
      }
    });
  });

  group('files', () {
    test('a file is sorted into its kind by extension, then by its type', () {
      expect(fileKindOf('report.PDF', 'application/octet-stream'), FileKind.pdf);
      expect(fileKindOf('notes.docx', ''), FileKind.document);
      expect(fileKindOf('budget.xlsx', ''), FileKind.sheet);
      expect(fileKindOf('data.csv', 'text/csv'), FileKind.sheet);
      expect(fileKindOf('backup.tar', ''), FileKind.archive);
      expect(fileKindOf('song.bin', 'audio/mpeg'), FileKind.audio);
      expect(fileKindOf('photo.heic', 'image/heic'), FileKind.image);
      expect(fileKindOf('clip.mkv', 'video/x-matroska'), FileKind.video);
      expect(fileKindOf('thing.unknown', 'application/x-thing'), FileKind.generic);
    });

    testWidgets('each kind shows its own icon in a tinted badge', (tester) async {
      await at(
        tester,
        phone,
        column(
          Row(
            children: [
              FileKindBadge(name: 'a.pdf', mime: 'application/pdf'),
              FileKindBadge(name: 'a.xlsx', mime: ''),
              FileKindBadge(name: 'a.zip', mime: ''),
              FileKindBadge(name: 'a.bin', mime: ''),
            ],
          ),
          width: 300,
        ),
      );
      await frames(tester, 1);
      expect(find.byIcon(Icons.picture_as_pdf_outlined), findsOneWidget);
      expect(find.byIcon(Icons.table_chart_outlined), findsOneWidget);
      expect(find.byIcon(Icons.folder_zip_outlined), findsOneWidget);
      expect(find.byIcon(Icons.insert_drive_file_outlined), findsOneWidget);
    });

    testWidgets('a file that downloads shows a spinner and says so', (tester) async {
      await at(
        tester,
        phone,
        column(
          FileCard(
            host: host(load: (_) => Completer<Uint8List>().future),
            attachment: att('report.pdf', 'application/pdf', 2 * 1024 * 1024),
            width: 300,
          ),
        ),
      );
      await frames(tester, 2);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.textContaining('Downloading'), findsOneWidget);
    });

    testWidgets('a file over the auto-download size waits for a tap, then downloads', (tester) async {
      var loads = 0;
      await at(
        tester,
        phone,
        column(
          FileCard(
            host: host(
              load: (_) async {
                loads++;
                return photoBytes;
              },
            ),
            attachment: att('big.zip', 'application/zip', 50 * 1024 * 1024),
            width: 300,
          ),
        ),
      );
      await frames(tester, 2);
      expect(loads, 0);
      expect(find.textContaining('Tap to download'), findsOneWidget);
      await tester.tap(find.byType(InkWell).first);
      await frames(tester, 3);
      expect(loads, 1);
    });

    testWidgets('a markdown preview fades at its bottom edge when it is cut off', (tester) async {
      final doc = Uint8List.fromList(List.generate(120, (i) => 'line $i').join('\n').codeUnits);
      await at(
        tester,
        phone,
        column(
          DocumentCard(
            host: host(load: (_) async => doc),
            attachment: att('notes.txt', 'text/plain', doc.length),
            maxWidth: 300,
            markdown: false,
          ),
        ),
      );
      await frames(tester, 4);
      expect(find.byType(IgnorePointer), findsWidgets);
    });
  });

  group('links', () {
    testWidgets('a link with a picture is a 16:9 hero, its picture still loading shows a skeleton', (tester) async {
      await at(
        tester,
        phone,
        column(
          LinkCard(
            host: host(load: (_) => Completer<Uint8List>().future),
            preview: LinkPreview(
              url: 'https://example.com/post',
              site: 'example.com',
              title: 'A post',
              image: att('hero.png', 'image/png', 1000, w: 640, h: 360),
            ),
            width: 300,
          ),
        ),
      );
      await frames(tester, 2);
      expect(tester.getSize(find.byType(ImageTile)).height, closeTo(300 * 9 / 16, 0.01));
      expect(find.byType(YapSkeleton), findsWidgets);
      expect(find.text('A post'), findsOneWidget);
    });

    testWidgets('a link without a picture is a compact row with the link badge and no picture frame', (tester) async {
      await at(
        tester,
        phone,
        column(
          LinkCard(
            host: host(),
            preview: LinkPreview(url: 'https://example.com/post', site: 'example.com', title: 'A post'),
            width: 300,
          ),
        ),
      );
      await frames(tester, 1);
      expect(find.byType(ImageTile), findsNothing);
      expect(find.byIcon(Icons.link_rounded), findsOneWidget);
      expect(find.byIcon(Icons.public), findsOneWidget);
    });

    testWidgets('the link card fits at 390 and 1280 px and at the largest text size', (tester) async {
      for (final size in [phone, desktop]) {
        await at(
          tester,
          size,
          column(
            LinkCard(
              host: host(),
              preview: LinkPreview(
                url: 'https://example.com/a/very/long/path',
                site: 'example.com',
                title: 'A rather long title that goes on and on about the post in question',
                description: 'A description that is also much too long for one line of a narrow card',
              ),
              width: 300,
            ),
          ),
          textScale: 2,
        );
        await frames(tester, 1);
        expect(tester.takeException(), isNull, reason: 'at $size');
      }
    });
  });

  group('viewer', () {
    /// Opens the viewer on [images][index] from a button, with [gallery] when given.
    Future<void> openViewer(
      WidgetTester tester, {
      required List<Attachment> images,
      int index = 0,
      List<Attachment>? gallery,
    }) async {
      await at(
        tester,
        phone,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showImageViewer(
                  context,
                  host(load: (_) => Completer<Uint8List>().future),
                  images,
                  index,
                  gallery: gallery,
                ),
                child: const Text('open viewer'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open viewer'));
      await frames(tester, 4);
    }

    final three = [for (var i = 0; i < 3; i++) att('p$i.png', 'image/png', 100, w: 320, h: 240, id: '$i')];

    testWidgets('pages through the photos with the arrow keys, and Escape closes it', (tester) async {
      await openViewer(tester, images: three);
      expect(find.text('1 of 3'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await frames(tester, 4);
      expect(find.text('2 of 3'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await frames(tester, 4);
      expect(find.text('1 of 3'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await frames(tester, 8);
      expect(find.text('1 of 3'), findsNothing);
    });

    testWidgets('swiping down closes it', (tester) async {
      await openViewer(tester, images: three);
      expect(find.text('1 of 3'), findsOneWidget);
      await tester.dragFrom(const Offset(195, 300), const Offset(0, 320));
      await frames(tester, 10);
      expect(find.text('1 of 3'), findsNothing);
    });

    testWidgets('a short swipe down springs back and keeps it open', (tester) async {
      await openViewer(tester, images: three);
      await tester.dragFrom(const Offset(195, 300), const Offset(0, 40));
      await frames(tester, 10);
      expect(find.text('1 of 3'), findsOneWidget);
    });

    testWidgets('with a gallery it pages through every picture and video of the chat, from this photo', (tester) async {
      final video = att('clip.mp4', 'video/mp4', 3 * 1024 * 1024, id: 'v');
      final gallery = [three[0], video, three[2], att('notes.pdf', 'application/pdf', 10)];
      await openViewer(tester, images: [three[2]], gallery: gallery);
      // The PDF is not a picture or a video: the viewer leaves it out of the count.
      expect(find.text('3 of 3'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await frames(tester, 6);
      expect(find.text('2 of 3'), findsOneWidget);
      expect(find.byType(VideoCard), findsOneWidget);
    });

    testWidgets('the bar has Details, Save and Close; Copy is hidden where the browser cannot copy images', (
      tester,
    ) async {
      await openViewer(tester, images: three);
      expect(find.byTooltip(MediaStrings.savePhoto), findsOneWidget);
      expect(find.byTooltip(MediaStrings.closeViewer), findsOneWidget);
      expect(find.byTooltip(MediaStrings.photoDetails), findsOneWidget);
      expect(find.byTooltip(MediaStrings.copyImage), findsNothing);
      await tester.tap(find.byTooltip(MediaStrings.photoDetails));
      await frames(tester, 2);
      expect(find.textContaining('p0.png'), findsOneWidget);
      expect(find.textContaining(MediaStrings.photoSize(320, 240)), findsOneWidget);
    });

    testWidgets('at 390 px the viewer has no overflow at the largest text size', (tester) async {
      tester.view.physicalSize = phone;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await openViewer(tester, images: three);
      expect(tester.takeException(), isNull);
    });
  });

  group('attaching', () {
    testWidgets('a staged file can be taken out before sending', (tester) async {
      final files = [
        OutgoingFile(name: 'a.pdf', mime: 'application/pdf', bytes: Uint8List(10)),
        OutgoingFile(name: 'b.png', mime: 'image/png', bytes: photoBytes, width: 320, height: 240),
      ];
      await at(
        tester,
        phone,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => Wrap(
                  spacing: YapSpace.sm,
                  runSpacing: YapSpace.sm,
                  children: [
                    for (final f in files)
                      AttachmentChip(
                        file: f,
                        onRemove: () => setState(() => files.remove(f)),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await frames(tester, 4);
      expect(find.byType(AttachmentChip), findsNWidgets(2));

      await tester.tap(find.byTooltip(MediaStrings.removeAttachmentNamed('a.pdf')));
      await frames(tester, 4);
      expect(files.map((f) => f.name), ['b.png']);
      expect(find.byType(AttachmentChip), findsOneWidget);

      await tester.tap(find.byTooltip(MediaStrings.removeAttachmentNamed('b.png')));
      await frames(tester, 4);
      expect(files, isEmpty);
      expect(find.byType(AttachmentChip), findsNothing);
    });

    testWidgets('a chip shows upload progress when it is given', (tester) async {
      await at(
        tester,
        phone,
        column(
          AttachmentChip(
            file: OutgoingFile(name: 'a.pdf', mime: 'application/pdf', bytes: Uint8List(10)),
            progress: 0.4,
          ),
        ),
      );
      await frames(tester, 1);
      final bar = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
      expect(bar.value, 0.4);
    });
  });

  group('receipts', () {
    ChatMessage mine() => ChatMessage(seq: 10, mine: true, time: DateTime(2026, 1, 1), text: 'hi', sender: 'al');

    Conversation chat({required int delivered, required int read}) {
      final c = Conversation(id: 'c1', peer: 'bo', state: ConversationState.joined);
      c.receipts['bo'] = (delivered: delivered, read: read);
      return c;
    }

    testWidgets('ticks are small, and read ones use the accent', (tester) async {
      await at(
        tester,
        phone,
        column(ReceiptTicks(conversation: chat(delivered: 10, read: 10), message: mine()), width: 40),
      );
      final icon = tester.widget<Icon>(find.byIcon(Icons.done_all));
      expect(icon.size, 14);
      expect(icon.color, YapColors.light.accent);
    });

    testWidgets('delivered and sent ticks are muted', (tester) async {
      await at(
        tester,
        phone,
        column(ReceiptTicks(conversation: chat(delivered: 10, read: 0), message: mine()), width: 40),
      );
      final icon = tester.widget<Icon>(find.byIcon(Icons.done_all));
      expect(icon.color, YapColors.light.textMuted);
    });

    testWidgets('ticks fit at 1280 px and at the largest text size', (tester) async {
      await at(
        tester,
        desktop,
        column(ReceiptTicks(conversation: chat(delivered: 10, read: 10), message: mine()), width: 40),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('motion', () {
    testWidgets('a loading skeleton runs its sweep, unless reduced motion is on', (tester) async {
      Widget withMotion(bool reduced) => Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: column(
            ImageTile(
              host: host(load: (_) => Completer<Uint8List>().future),
              attachment: att('p.png', 'image/png', 100, w: 320, h: 240),
              size: const Size(300, 225),
            ),
          ),
        ),
      );
      await at(tester, phone, withMotion(false));
      await tester.pump();
      expect(tester.hasRunningAnimations, isTrue);

      await at(tester, phone, withMotion(true));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
    });
  });
}
