// Verification tests for Wave-1 Neon Engineer 3:
// - Mobile web viewport lock & yap_viewport.js (strict CSP, no inline scripts)
// - Web back-button history & viewport helper API
// - Keyboard GIF / HTML data-URI paste & animated AttachmentChip preview
// - AttachmentImageProvider (ImageCache sync hit, bounded static decode, animated bypass)
// - ImageTile foreground InkWell, zero-Opacity fade, retry & peek cache hit
// - ImageViewer lazy TransformationController, panEnabled: false when unzoomed, animated GIF safe
// - FileCard O(1) split stem + extension (no LayoutBuilder / TextPainter loop)
// - DocumentCard 16 KB inline cap, 200 KB reader, placeholder height & Markdown memoization
// - Link split LRU eviction & plain-text fast path

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/attachments.dart';
import 'package:yappitron/src/ui/chat/composer.dart';
import 'package:yappitron/src/ui/chat/paste_naming.dart';
import 'package:yappitron/src/ui/media/attachment_image_provider.dart';
import 'package:yappitron/src/ui/media/classify.dart';
import 'package:yappitron/src/ui/media/document_card.dart';
import 'package:yappitron/src/ui/media/file_card.dart';
import 'package:yappitron/src/ui/media/image_tile.dart';
import 'package:yappitron/src/ui/media/image_viewer.dart';
import 'package:yappitron/src/ui/media/links.dart';
import 'package:yappitron/src/ui/media/media_host.dart';
import 'package:yappitron/src/ui/strings/chat.dart';
import 'package:yappitron/src/ui/strings/media.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/web_history.dart';

/// Valid 1x1 transparent GIF89a.
final Uint8List _gif1x1 = base64Decode('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7');

/// Valid 2x2 PNG.
final Uint8List _png2x2 = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGPkOiHHwMDAxMDAwMDAAAALVgD0I4hqmwAAAABJRU5ErkJggg==',
);

Attachment _att(String id, String name, String mime, int size, {int? w, int? h}) =>
    Attachment(id: id, key: Uint8List(32), name: name, mime: mime, size: size, width: w, height: h);

Widget _hostApp(Widget child, {double width = 390, bool reducedMotion = false}) => MaterialApp(
  theme: yapTheme(Brightness.light),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reducedMotion),
      child: Scaffold(
        body: Center(
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('mobile web viewport & strict CSP', () {
    test('index.html sets interactive-widget=resizes-content, locks html/body, and has no inline scripts', () {
      final html = File('web/index.html').readAsStringSync();
      expect(html, contains('interactive-widget=resizes-content'));
      expect(html, contains('position: fixed;'));
      expect(html, contains('overscroll-behavior: none;'));
      expect(html, contains('overflow: hidden;'));
      expect(html, contains('<script src="yap_viewport.js" defer></script>'));

      // Strict CSP: every <script ...> tag must have a src attribute and empty body.
      final scriptTags = RegExp(r'<script\b([^>]*)>([\s\S]*?)</script>', caseSensitive: false).allMatches(html);
      expect(scriptTags, isNotEmpty);
      for (final m in scriptTags) {
        expect(m.group(1), contains('src='), reason: 'inline script violates strict CSP');
        expect(m.group(2)!.trim(), isEmpty, reason: 'script body must be empty for strict CSP');
      }
    });

    test('yap_viewport.js handles visualViewport, focusout settle, and exposes yapResetViewport', () {
      final js = File('web/yap_viewport.js').readAsStringSync();
      expect(js, contains('visualViewport'));
      expect(js, contains("'focusout'"));
      expect(js, contains('120'));
      expect(js, contains('380'));
      expect(js, contains('yapResetViewport'));
      expect(js, contains("new Event('resize')"));
    });

    test('web_history stub API is safe on non-web platforms', () {
      initWebBackHandler(() => true);
      pushWebRouteState();
      popWebRouteState();
      resetWebViewport();
    });
  });

  group('keyboard GIF paste & AttachmentChip', () {
    test('photoAccept includes image/gif and .gif', () {
      expect(photoAccept, contains('image/gif'));
      expect(photoAccept, contains('.gif'));
    });

    test('extractDataUriImagesFromHtml extracts GIF/PNG/JPEG/WebP data URIs and ignores remote URLs & 0-byte data', () {
      final gifB64 = base64Encode(_gif1x1);
      final pngB64 = base64Encode(_png2x2);
      final html = '''
        <p>hello</p>
        <img src="https://evil.example/tracker.gif">
        <img src="http://evil.example/x.png">
        <img src="data:image/svg+xml;base64,${base64Encode(utf8.encode('<svg/>'))}">
        <img src="data:image/gif;base64,">
        <img alt="g" src="data:image/gif;base64,$gifB64">
        <IMG SRC='DATA:IMAGE/PNG;BASE64, $pngB64 '>
      ''';
      final extracted = extractDataUriImagesFromHtml(html);
      expect(extracted, hasLength(2));
      expect(extracted[0].mime, 'image/gif');
      expect(extracted[0].bytes, _gif1x1);
      expect(extracted[1].mime, 'image/png');
      expect(extracted[1].bytes, _png2x2);
    });

    test('extractDataUriImagesFromHtml skips invalid base64 and non-data URLs cleanly', () {
      expect(extractDataUriImagesFromHtml('<img src="https://example.com/a.gif">'), isEmpty);
      expect(extractDataUriImagesFromHtml('<img src="data:image/gif;base64,!!!not-base64!!!">'), isEmpty);
      expect(extractDataUriImagesFromHtml('plain text without images'), isEmpty);
    });

    test('isAnimatedImageBytes detects GIF and distinguishes static PNG', () {
      expect(isAnimatedImageBytes(_gif1x1), isTrue);
      expect(isAnimatedImageBytes(_png2x2), isFalse);
    });

    testWidgets('AttachmentChip omits cacheWidth for animated GIFs and sets cacheWidth for static PNGs', (tester) async {
      await tester.pumpWidget(
        _hostApp(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AttachmentChip(file: OutgoingFile(name: 'cat.gif', mime: 'image/gif', bytes: _gif1x1)),
              AttachmentChip(file: OutgoingFile(name: 'pic.png', mime: 'image/png', bytes: _png2x2)),
            ],
          ),
        ),
      );
      await tester.pump();
      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(2));
      // GIF must NOT be wrapped in ResizeImage so animation frames remain intact.
      expect(images[0].image, isA<MemoryImage>());
      // Static PNG is wrapped in ResizeImage via cacheWidth.
      expect(images[1].image, isA<ResizeImage>());
    });
  });

  group('AttachmentImageProvider & ImageTile', () {
    test('computeBoundedDecodeSize bounds tall screenshots without upscaling small images', () {
      // 1170 x 12000 tall phone screenshot bounded by 900 x 1600 -> aspect-preserving 156 x 1600.
      final tall = computeBoundedDecodeSize(
        intrinsicWidth: 1170,
        intrinsicHeight: 12000,
        maxWidth: 900,
        maxHeight: 1600,
      );
      expect(tall.height, 1600);
      expect(tall.width, 156);

      // Small 200 x 150 image never upscales.
      final small = computeBoundedDecodeSize(
        intrinsicWidth: 200,
        intrinsicHeight: 150,
        maxWidth: 900,
        maxHeight: 1600,
      );
      expect(small.width, 200);
      expect(small.height, 150);
    });

    test('AttachmentImageKey equality & hashCode', () {
      const a = AttachmentImageKey(attachmentId: 'id-1', decodeWidth: 600, decodeHeight: 450);
      const b = AttachmentImageKey(attachmentId: 'id-1', decodeWidth: 600, decodeHeight: 450);
      const c = AttachmentImageKey(attachmentId: 'id-1', decodeWidth: 600, decodeHeight: 900);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
    });

    testWidgets('ImageTile uses peek synchronously, caches in ImageCache on scroll-back, and avoids Opacity saveLayer', (
      tester,
    ) async {
      PaintingBinding.instance.imageCache.clear();
      var loadCalls = 0;
      var peekCalls = 0;
      final a = _att('cached-photo-1', 'pic.png', 'image/png', _png2x2.length, w: 200, h: 150);
      final host = MediaHost(
        load: (_) async {
          loadCalls++;
          return _png2x2;
        },
        peek: (att) {
          peekCalls++;
          return att.id == a.id ? _png2x2 : null;
        },
        save: (_, _) async {},
      );

      var tapped = 0;
      await tester.pumpWidget(
        _hostApp(
          ImageTile(
            host: host,
            attachment: a,
            size: const Size(200, 150),
            onTap: () => tapped++,
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(loadCalls, 0, reason: 'peek hit must not call async load');
      expect(peekCalls, greaterThan(0));
      expect(find.byType(TweenAnimationBuilder<double>), findsNothing);
      expect(find.byType(Opacity), findsNothing);

      // Foreground InkWell sits inside Material(type: MaterialType.transparency) and handles taps.
      await tester.tap(find.byType(ImageTile));
      await tester.pump();
      expect(tapped, 1);

      // Unmount and remount with a host whose peek returns null and load counts calls:
      // ImageCache serves it synchronously on frame 1 with zero load calls!
      await tester.pumpWidget(_hostApp(const SizedBox()));
      var reloadCalls = 0;
      final coldHost = MediaHost(
        load: (_) async {
          reloadCalls++;
          return _png2x2;
        },
        peek: (_) => null,
        save: (_, _) async {},
      );
      await tester.pumpWidget(
        _hostApp(
          ImageTile(host: coldHost, attachment: a, size: const Size(200, 150)),
        ),
      );
      await tester.pump();
      expect(reloadCalls, 0, reason: 'ImageCache serves scrolled-back tile without re-downloading');
    });
  });

  group('ImageViewer scroll & zoom ergonomics', () {
    testWidgets('unzoomed viewer sets panEnabled: false on InteractiveViewer and uses lazy single controller', (
      tester,
    ) async {
      final items = [
        for (var i = 0; i < 12; i++) _att('v-$i', 'p$i.png', 'image/png', _png2x2.length, w: 200, h: 150),
      ];
      final loadedPages = <String>[];
      final host = MediaHost(
        load: (a) async {
          loadedPages.add(a.id);
          return _png2x2;
        },
        save: (_, _) async {},
      );

      await tester.pumpWidget(
        _hostApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showImageViewer(context, host, items, 0),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final ivFinder = find.byType(InteractiveViewer);
      expect(ivFinder, findsOneWidget);
      final iv = tester.widget<InteractiveViewer>(ivFinder);
      expect(iv.panEnabled, isFalse, reason: 'unzoomed InteractiveViewer must not fight PageView or dismiss drag');

      // Page right twice and ensure keyboard navigation still works cleanly with fresh lazy controller.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('2 of 12'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('3 of 12'), findsOneWidget);
    });

    testWidgets('viewer decodes animated GIF without ResizeImage', (tester) async {
      final gif = _att('gif-1', 'anim.gif', 'image/gif', _gif1x1.length, w: 100, h: 100);
      final host = MediaHost(load: (_) async => _gif1x1, save: (_, _) async {});

      await tester.pumpWidget(
        _hostApp(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showImageViewer(context, host, [gif], 0),
              child: const Text('open-gif'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-gif'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final img = tester.widget<Image>(find.byType(Image));
      expect(img.image, isA<MemoryImage>(), reason: 'animated GIF must not be downscaled via ResizeImage');
    });
  });

  group('FileCard O(1) stem+extension layout', () {
    test('splitFileNameForDisplay splits stem and extension cleanly', () {
      expect(splitFileNameForDisplay('report-final-v2.pdf'), ('report-final-v2', '.pdf'));
      expect(splitFileNameForDisplay('.bashrc'), ('.bashrc', ''));
      expect(splitFileNameForDisplay('README'), ('README', ''));
      expect(splitFileNameForDisplay('archive.tar.gz'), ('archive.tar', '.gz'));
    });

    testWidgets('FileCard renders stem with ellipsis and extension without LayoutBuilder', (tester) async {
      await tester.pumpWidget(
        _hostApp(
          FileCard(
            host: MediaHost(load: (_) async => Uint8List(4), save: (_, _) async {}),
            attachment: _att('f1', 'quarterly-financial-report-final-version-2.pdf', 'application/pdf', 2048),
            width: 260,
          ),
        ),
      );
      await tester.pump();
      expect(
        find.descendant(of: find.byType(FileCard), matching: find.byType(LayoutBuilder)),
        findsNothing,
      );
      expect(find.text('quarterly-financial-report-final-version-2'), findsOneWidget);
      expect(find.text('.pdf'), findsOneWidget);
    });
  });

  group('DocumentCard 16 KB inline cap, 200 KB reader & memoization', () {
    testWidgets('inline preview caps at 16 KB while full-screen Open reader shows up to 200 KB', (tester) async {
      // Build a ~24 KB file: first 16 KB is 'A's, tail contains a unique marker after 18 KB.
      final head = 'A' * (kInlineDocumentPreviewBytes + 2048);
      const tailMarker = 'TAIL_MARKER_ONLY_IN_READER';
      final fullText = '$head\n$tailMarker\n';
      final bytes = Uint8List.fromList(utf8.encode(fullText));

      await tester.pumpWidget(
        _hostApp(
          DocumentCard(
            host: MediaHost(load: (_) async => bytes, save: (_, _) async {}),
            attachment: _att('doc-24k', 'notes.txt', 'text/plain', bytes.length),
            maxWidth: 300,
            markdown: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Inline card does not decode past 16 KB, so tailMarker is absent inline.
      expect(find.textContaining(tailMarker), findsNothing);
      expect(find.text(MediaStrings.open), findsOneWidget);

      // Opening the full-screen reader decodes up to 200 KB and shows the tail marker.
      await tester.tap(find.text(MediaStrings.open));
      await tester.pumpAndSettle();
      expect(find.textContaining(tailMarker), findsOneWidget);
    });

    testWidgets('DocumentCard reserves consistent height while loading markdown and memoizes MarkdownBody on rebuild', (
      tester,
    ) async {
      final completer = Completer<Uint8List>();
      final host = MediaHost(load: (_) => completer.future, save: (_, _) async {});
      final doc = _att('md-1', 'spec.md', 'text/markdown', 512);
      var counter = 0;
      late StateSetter rebuildParent;

      await tester.pumpWidget(
        _hostApp(
          StatefulBuilder(
            builder: (context, setState) {
              rebuildParent = setState;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('tick $counter'),
                  DocumentCard(host: host, attachment: doc, maxWidth: 300, markdown: true),
                ],
              );
            },
          ),
        ),
      );
      await tester.pump();

      final loadingHeight = tester.getSize(find.byType(DocumentCard)).height;
      expect(loadingHeight, greaterThanOrEqualTo(320));

      completer.complete(Uint8List.fromList(utf8.encode('# Hello\n\nSome **bold** text.')));
      await tester.pumpAndSettle();

      final loadedHeight = tester.getSize(find.byType(DocumentCard)).height;
      expect(loadedHeight, closeTo(loadingHeight, 1.0));

      final firstMarkdown = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
      rebuildParent(() => counter++);
      await tester.pump();
      final secondMarkdown = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
      expect(identical(firstMarkdown, secondMarkdown), isTrue, reason: 'MarkdownBody must be memoized across rebuilds');
    });
  });

  group('Link split fast-path & LRU cache', () {
    test('plain strings bypass the cache and LRU evicts oldest entry instead of clearing all', () {
      debugClearLinkSplitCache();

      // Plain strings without http/HTTP/www./:// bypass the cache completely.
      final plain = debugSplitLinksMemo('hey are we still on for lunch today?');
      expect(plain, hasLength(1));
      expect(plain.single.isLink, isFalse);
      expect(debugLinkSplitCacheLength, 0);

      // Fill cache to 256 entries, then touch entry 0 to make it MRU, then insert entry 256.
      for (var i = 0; i < 256; i++) {
        debugSplitLinksMemo('check https://example.com/$i');
      }
      expect(debugLinkSplitCacheLength, 256);

      // Promote entry 0 to MRU; entry 1 becomes LRU.
      final hit0 = debugSplitLinksMemo('check https://example.com/0');
      expect(hit0.any((p) => p.isLink), isTrue);

      // Adding a 257th entry evicts only 1 entry (LRU), NOT clearing all 256 entries!
      debugSplitLinksMemo('check https://example.com/256');
      expect(debugLinkSplitCacheLength, 256);
    });
  });

  group('wildcard/JPG MIME, same-origin blob HTML, extensionless picks & composer polish', () {
    test('pastedFileMime handles wildcards, malformed types, image/jpg normalization, and extensionless bytes', () {
      expect(
        pastedFileMime(rawType: 'image/*', rawName: '', bytes: _gif1x1),
        'image/gif',
      );
      expect(
        pastedFileMime(rawType: '*/*', rawName: '1000048291', bytes: _png2x2),
        'image/png',
      );
      expect(
        pastedFileMime(rawType: 'image/*', rawName: '1000048291', bytes: _gif1x1),
        'image/gif',
      );
      expect(
        pastedFileMime(rawType: 'image/jpg', rawName: '', bytes: Uint8List(0)),
        'image/jpeg',
      );
      expect(
        pastedFileMime(rawType: 'IMAGE/JPG; charset=binary', rawName: '', bytes: Uint8List(0)),
        'image/jpeg',
      );
      expect(
        pastedFileMime(rawType: 'not-a-mime', rawName: '', bytes: _png2x2),
        'image/png',
      );
      expect(
        pastedFileMime(rawType: '', rawName: '1000048291', bytes: _gif1x1),
        'image/gif',
      );
    });

    test('prepareOutgoingFile sniffs extensionless Android picks with empty or wildcard MIME', () async {
      final gif = await prepareOutgoingFile('1000048291', _gif1x1, mime: '');
      expect(gif.mime, 'image/gif');
      expect(gif.name, '1000048291');

      final png = await prepareOutgoingFile('', _png2x2, mime: 'image/*');
      expect(png.mime, 'image/png');
      expect(png.name, 'image.png');

      final jpg = await prepareOutgoingFile('photo.jpg', _png2x2, mime: 'image/jpg');
      expect(jpg.mime, 'image/jpeg');
    });

    test('extractDataUriImagesFromHtml accepts data:image/jpg and normalizes to image/jpeg', () {
      final jpegBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
      final html = '<img src="data:image/jpg;base64,${base64Encode(jpegBytes)}">';
      final extracted = extractDataUriImagesFromHtml(html);
      expect(extracted, hasLength(1));
      expect(extracted.single.mime, 'image/jpeg');
      expect(extracted.single.bytes, jpegBytes);
    });

    test('extractSameOriginBlobUrlsFromHtml accepts same-origin blobs and rejects cross-origin/http/javascript', () {
      const origin = 'https://yap.leafyserver.tech';
      const html = '''
        <img src="blob:https://yap.leafyserver.tech/550e8400-e29b-41d4-a716-446655440000">
        <img src='blob:https://yap.leafyserver.tech/second-blob-id'>
        <img src="blob:https://evil.example/550e8400-e29b-41d4-a716-446655440000">
        <img src="blob:https://yap.leafyserver.tech.evil.example/sneaky">
        <img src="https://yap.leafyserver.tech/normal.gif">
        <img src="http://yap.leafyserver.tech/insecure.png">
        <img src="javascript:alert(1)">
      ''';
      final urls = extractSameOriginBlobUrlsFromHtml(html, origin);
      expect(urls, [
        'blob:https://yap.leafyserver.tech/550e8400-e29b-41d4-a716-446655440000',
        'blob:https://yap.leafyserver.tech/second-blob-id',
      ]);
      expect(extractSameOriginBlobUrlsFromHtml(html, 'null'), isEmpty);
      expect(extractSameOriginBlobUrlsFromHtml(html, ''), isEmpty);

      // Capped at maxAttachmentsPerMessage.
      final many = [
        for (var i = 0; i < maxAttachmentsPerMessage + 5; i++)
          '<img src="blob:https://yap.leafyserver.tech/id-$i">',
      ].join();
      expect(
        extractSameOriginBlobUrlsFromHtml(many, origin),
        hasLength(maxAttachmentsPerMessage),
      );
    });

    testWidgets(
      'ChatComposer configures contentInsertionConfiguration by edit state, reports null data errors, and styles _PlusButton',
      (tester) async {
        final app = _StubComposerApp();
        final conv = Conversation(id: 'conv-1', peer: 'bob', state: ConversationState.joined);
        final controller = TextEditingController();
        final focus = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focus.dispose);

        AttachKind? pickedKind;
        Widget buildComposer({ChatMessage? editing, PickFiles? pickFiles}) => _hostApp(
          ChatComposer(
            app: app,
            conversation: conv,
            controller: controller,
            focus: focus,
            enabled: true,
            hint: 'Message bob',
            replyTo: null,
            editing: editing,
            onCancelReply: () {},
            onCancelEdit: () {},
            onChanged: (_) {},
            onFailed: (_, _) {},
            onSentUndoable: (_) {},
            pickFiles: pickFiles ??
                (kind) async {
                  pickedKind = kind;
                  return const [];
                },
          ),
        );

        await tester.pumpWidget(buildComposer());
        await tester.pump();

        // When editing == null: contentInsertionConfiguration is enabled with 'image/*' LAST.
        final field = tester.widget<TextField>(find.byType(TextField));
        final cfg = field.contentInsertionConfiguration;
        expect(cfg, isNotNull);
        expect(
          cfg!.allowedMimeTypes,
          const <String>['image/gif', 'image/png', 'image/jpeg', 'image/webp', 'image/*'],
        );

        // Null content.data surfaces ChatStrings.couldNotAttach instead of failing silently.
        cfg.onContentInserted(
          const KeyboardInsertedContent(uri: 'content://keyboard/123', mimeType: 'image/gif'),
        );
        await tester.pump();
        expect(find.text(ChatStrings.couldNotAttach), findsOneWidget);

        // _PlusButton uses pill borderRadius and exposes the GIF menu item.
        final menuBtn = tester.widget<PopupMenuButton<AttachKind>>(
          find.byType(PopupMenuButton<AttachKind>),
        );
        expect(menuBtn.borderRadius, BorderRadius.circular(YapRadius.pill));

        await tester.tap(find.byTooltip(ChatStrings.attachTooltip));
        await tester.pumpAndSettle();
        expect(find.text(MediaStrings.attachPhotoOrVideo), findsOneWidget);
        expect(find.text(MediaStrings.attachGif), findsOneWidget);
        expect(find.text(MediaStrings.attachFile), findsOneWidget);

        await tester.tap(find.text(MediaStrings.attachGif));
        await tester.pumpAndSettle();
        expect(pickedKind, AttachKind.gif);

        // ApiException from pickFiles (e.g. clipboard empty) surfaces cleanly in the composer error slot.
        await tester.pumpWidget(
          buildComposer(
            pickFiles: (_) async => throw ApiException(0, MediaStrings.clipboardNoImage),
          ),
        );
        await tester.pump();
        await tester.tap(find.byTooltip(ChatStrings.attachTooltip));
        await tester.pumpAndSettle();
        await tester.tap(find.text(MediaStrings.attachGif));
        await tester.pumpAndSettle();
        expect(find.text(MediaStrings.clipboardNoImage), findsOneWidget);

        // When editing != null: contentInsertionConfiguration is disabled (null).
        final editable = ChatMessage(
          seq: 1,
          mine: true,
          time: DateTime.now(),
          text: 'hello',
          sender: 'alice',
        );
        await tester.pumpWidget(buildComposer(editing: editable));
        await tester.pump();
        final editingField = tester.widget<TextField>(find.byType(TextField));
        expect(editingField.contentInsertionConfiguration, isNull);
      },
    );
  });
}

class _StubComposerApp extends Fake implements YapApp {}
