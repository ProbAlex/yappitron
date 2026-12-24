// Layout audit across phone, tablet and desktop widths, light and dark, at 100% and 200% text:
// the compose action, the chat and group banners, the group info screen and the media cards.
// Long names and long copy are used so overflow, clipping and cramped controls show up.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings_device.dart';
import 'package:yappitron/src/ui/chat/chat_banners.dart';
import 'package:yappitron/src/ui/groups/group_chrome.dart';
import 'package:yappitron/src/ui/groups/group_info_screen.dart';
import 'package:yappitron/src/ui/home/compose.dart';
import 'package:yappitron/src/ui/media/file_card.dart';
import 'package:yappitron/src/ui/media/image_tile.dart';
import 'package:yappitron/src/ui/media/layout.dart';
import 'package:yappitron/src/ui/media/media_host.dart';
import 'package:yappitron/src/ui/media/video_card.dart';
import 'package:yappitron/src/ui/strings/chat.dart';
import 'package:yappitron/src/ui/strings/chat_actions.dart';
import 'package:yappitron/src/ui/strings/groups.dart';
import 'package:yappitron/src/ui/strings/home.dart';
import 'package:yappitron/src/ui/strings/media.dart';
import 'package:yappitron/src/ui/theme/skeleton.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

late YapCore _core;

const _sizes = [
  Size(360, 800),
  Size(390, 844),
  Size(768, 1024),
  Size(1280, 800),
];
const _brightnesses = [Brightness.light, Brightness.dark];
const _scales = [1.0, 2.0];

const _longUser =
    'alexandria-the-very-long-username-that-keeps-going-and-going-1234567890';
const _longName =
    'Quarterly Planning and Neighbourhood Garden Committee Rota for Saturday Morning';
const _longFile =
    'quarterly-financial-report-final-version-with-a-very-long-name-2026.pdf';

Future<void> _pump(
  WidgetTester tester,
  Size size,
  Brightness brightness,
  double textScale,
  Widget home, {
  bool reducedMotion = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      theme: yapTheme(Brightness.light),
      darkTheme: yapTheme(Brightness.dark),
      themeMode: brightness == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
      debugShowCheckedModeBanner: false,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: size,
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reducedMotion,
        ),
        child: child!,
      ),
      home: home,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

YapApp _app() {
  final app = YapApp(
    core: _core,
    store: MemoryStore(),
    serverUrl: 'http://127.0.0.1:9',
  );
  app.username = 'me';
  app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 3)));
  return app;
}

Conversation _request() => Conversation(
  id: 'req',
  peer: _longUser,
  state: ConversationState.invited,
  kind: 'dm',
);

Conversation _stale() => Conversation(
  id: 'stale',
  peer: _longUser,
  state: ConversationState.joined,
  kind: 'dm',
  stale: true,
);

Conversation _inviteGroup() => Conversation(
  id: 'invite-group',
  peer: '$_longUser, other-long-name-for-the-group-list',
  state: ConversationState.invited,
  kind: 'group',
  name: _longName,
  creator: _longUser,
  members: [
    GroupMember(username: _longUser, state: 'joined'),
    GroupMember(
      username: 'other-long-name-for-the-group-list',
      state: 'joined',
    ),
  ],
);

Conversation _longGroup() => Conversation(
  id: 'long-group',
  peer:
      '$_longUser, second-long-username-for-the-member-list, third-long-username',
  state: ConversationState.joined,
  kind: 'group',
  name: _longName,
  creator: 'me',
  members: [
    GroupMember(username: 'me', state: 'joined'),
    GroupMember(username: _longUser, state: 'joined'),
    GroupMember(
      username: 'second-long-username-for-the-member-list',
      state: 'invited',
    ),
    GroupMember(username: 'third-long-username', state: 'declined'),
    GroupMember(username: 'fourth-long-username-that-left', state: 'left'),
  ],
);

Widget _bannersPage(
  YapApp app,
  Conversation request,
  Conversation stale,
  Conversation invite,
) => Scaffold(
  body: Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: YapLayout.maxChatWidth),
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: YapSpace.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 56,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [ComposeButton(app: app)],
              ),
            ),
            RequestBar(app: app, conversation: request),
            StaleBar(app: app, conversation: stale),
            const NoticeBar(text: ChatStrings.declinedBanner),
            NoticeBar(text: ChatActionStrings.blockedNotice(_longUser)),
            GroupInviteBanner(app: app, conversation: invite),
            const GroupRemovedBanner(),
            Padding(
              padding: const EdgeInsets.only(top: YapSpace.xs),
              child: Row(
                children: [
                  Expanded(
                    child: NoticeBar(
                      text: ChatActionStrings.blockedNotice(_longUser),
                    ),
                  ),
                  TextButton(
                    onPressed: () {},
                    child: const Text(ChatActionStrings.unblock),
                  ),
                ],
              ),
            ),
            const ChatSkeleton(),
            const EmptyChat(),
          ],
        ),
      ),
    ),
  ),
);

Widget _groupInfoPage(YapApp app, Conversation group) =>
    GroupInfoScreen(app: app, conversationId: group.id, onChatSettings: () {});

Attachment _att(
  String name,
  String mime,
  int size, {
  int? width,
  int? height,
}) => Attachment(
  id: 'id-$name',
  key: Uint8List(32),
  name: name,
  mime: mime,
  size: size,
  width: width,
  height: height,
);

MediaHost _host({
  Future<Uint8List> Function(Attachment)? load,
  AutoLoadRules autoLoad = const AutoLoadRules(),
}) => MediaHost(
  load: load ?? (_) async => Uint8List.fromList(const [1, 2, 3, 4]),
  save: (_, _) async {},
  autoLoad: autoLoad,
);

Widget _mediaPage(double width) {
  final pending = _host(load: (_) => Completer<Uint8List>().future);
  final failing = _host(load: (_) async => throw Exception('offline'));
  final loaded = _host();
  final videoLoading = _host(
    autoLoad: const AutoLoadRules(videos: true),
    load: (_) => Completer<Uint8List>().future,
  );
  final image = _att(
    'a-photo-with-a-long-name-for-the-chat.jpeg',
    'image/jpeg',
    120000,
    width: 1200,
    height: 1600,
  );
  return Scaffold(
    body: SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: YapSpace.md),
      child: Center(
        child: SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ImageTile(
                host: pending,
                attachment: image,
                size: Size(width, width * 1.2),
                onTap: () {},
              ),
              const SizedBox(height: YapSpace.md),
              ImageGroup(
                host: failing,
                images: [
                  for (var i = 0; i < 5; i++)
                    _att(
                      'grid-photo-$i-with-a-long-name.png',
                      'image/png',
                      20000,
                      width: 1200,
                      height: 900,
                    ),
                ],
                maxWidth: width,
              ),
              const SizedBox(height: YapSpace.md),
              VideoCard(
                host: pending,
                attachment: _att(
                  '${_longName.toLowerCase().replaceAll(' ', '-')}.mp4',
                  'video/mp4',
                  3 * 1024 * 1024,
                ),
                maxWidth: width,
              ),
              const SizedBox(height: YapSpace.md),
              VideoCard(
                host: loaded,
                attachment: _att(
                  'too-large-video-for-the-browser.mp4',
                  'video/mp4',
                  200 * 1024 * 1024,
                ),
                maxWidth: width,
              ),
              const SizedBox(height: YapSpace.md),
              VideoCard(
                host: videoLoading,
                attachment: _att(
                  'downloading-video.mp4',
                  'video/mp4',
                  3 * 1024 * 1024,
                ),
                maxWidth: width,
              ),
              const SizedBox(height: YapSpace.md),
              FileCard(
                host: pending,
                attachment: _att(_longFile, 'application/pdf', 2 * 1024 * 1024),
                width: width,
              ),
              const SizedBox(height: YapSpace.md),
              FileCard(
                host: loaded,
                attachment: _att(_longFile, 'application/pdf', 2048),
                width: width,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

void _expectNoOverflow(WidgetTester tester, String context) {
  expect(tester.takeException(), isNull, reason: context);
}

void main() {
  setUpAll(() async {
    _core = YapCore(await openBackend());
  });

  testWidgets('compose and banners fit every size, theme and text scale', (
    tester,
  ) async {
    final app = _app();
    final request = _request();
    final stale = _stale();
    final invite = _inviteGroup();
    app
      ..debugAddConversation(request)
      ..debugAddConversation(stale)
      ..debugAddConversation(invite);
    for (final size in _sizes) {
      for (final brightness in _brightnesses) {
        for (final scale in _scales) {
          final label = '${size.width}x${size.height} $brightness ${scale}x';
          await _pump(
            tester,
            size,
            brightness,
            scale,
            _bannersPage(app, request, stale, invite),
          );
          _expectNoOverflow(tester, 'banners $label');
          expect(
            find.byTooltip(HomeStrings.composeTooltip),
            findsOneWidget,
            reason: label,
          );
          expect(
            find.text(ChatStrings.accept),
            findsNWidgets(2),
            reason: label,
          );
          expect(
            find.text(ChatStrings.decline),
            findsNWidgets(2),
            reason: label,
          );
          expect(
            find.text(ChatStrings.startNewChat),
            findsOneWidget,
            reason: label,
          );
          expect(
            find.text(ChatStrings.declinedBanner),
            findsOneWidget,
            reason: label,
          );
        }
      }
    }
  });

  testWidgets(
    'group info members and controls fit every size, theme and text scale',
    (tester) async {
      final app = _app();
      final group = _longGroup();
      app.debugAddConversation(group);

      for (final size in _sizes) {
        for (final brightness in _brightnesses) {
          for (final scale in _scales) {
            final label =
                'group info ${size.width}x${size.height} $brightness ${scale}x';
            await _pump(
              tester,
              size,
              brightness,
              scale,
              _groupInfoPage(app, group),
            );
            _expectNoOverflow(tester, label);
            expect(find.text(group.title), findsWidgets, reason: label);
            await tester.ensureVisible(find.text(GroupStrings.addMember));
            await tester.pumpAndSettle();
            await tester.ensureVisible(find.text(GroupStrings.leaveGroup));
            await tester.pumpAndSettle();
            _expectNoOverflow(tester, '$label scrolled');
          }
        }
      }
    },
  );

  testWidgets('group info dialogs fit a phone at 200% text', (tester) async {
    final app = _app();
    final group = _longGroup();
    app.debugAddConversation(group);
    for (final brightness in _brightnesses) {
      await _pump(
        tester,
        const Size(360, 800),
        brightness,
        2.0,
        _groupInfoPage(app, group),
      );
      await tester.ensureVisible(find.text(GroupStrings.name).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(GroupStrings.name).first);
      await tester.pumpAndSettle();
      _expectNoOverflow(tester, 'rename dialog $brightness');
      await tester.tap(find.text(GroupStrings.cancel));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text(GroupStrings.addMember));
      await tester.pumpAndSettle();
      await tester.tap(find.text(GroupStrings.addMember));
      await tester.pumpAndSettle();
      _expectNoOverflow(tester, 'add member dialog $brightness');
      await tester.tap(find.text(GroupStrings.cancel));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text(GroupStrings.leaveGroup));
      await tester.pumpAndSettle();
      await tester.tap(find.text(GroupStrings.leaveGroup));
      await tester.pumpAndSettle();
      _expectNoOverflow(tester, 'leave dialog $brightness');
      await tester.tap(find.text(GroupStrings.cancel));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('media cards fit every size, theme and text scale', (
    tester,
  ) async {
    for (final size in _sizes) {
      final column = size.width < YapLayout.maxChatWidth
          ? size.width
          : YapLayout.maxChatWidth;
      final width = mediaMaxWidth(column);
      for (final brightness in _brightnesses) {
        for (final scale in _scales) {
          final label =
              'media ${size.width}x${size.height} $brightness ${scale}x';
          await _pump(tester, size, brightness, scale, _mediaPage(width));
          await tester.pump(const Duration(milliseconds: 300));
          _expectNoOverflow(tester, label);
          expect(find.byType(YapSkeleton), findsWidgets, reason: label);
          expect(find.text(MediaStrings.tryAgain), findsWidgets, reason: label);
          expect(find.byType(FileCard), findsNWidgets(2), reason: label);
        }
      }
    }
  });

  testWidgets('loading skeletons stay still with reduced motion', (
    tester,
  ) async {
    final host = _host(load: (_) => Completer<Uint8List>().future);
    await _pump(
      tester,
      const Size(390, 844),
      Brightness.dark,
      1.0,
      Scaffold(
        body: Center(
          child: ImageTile(
            host: host,
            attachment: _att(
              'still.png',
              'image/png',
              1000,
              width: 400,
              height: 300,
            ),
            size: const Size(300, 225),
          ),
        ),
      ),
      reducedMotion: true,
    );
    expect(find.byType(YapSkeleton), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets(
    'tap targets stay at least 44 px and names reach screen readers',
    (tester) async {
      final app = _app();
      final request = _request();
      final group = _longGroup();
      app
        ..debugAddConversation(request)
        ..debugAddConversation(group);
      final semantics = tester.ensureSemantics();
      try {
        await _pump(
          tester,
          const Size(390, 844),
          Brightness.light,
          1.0,
          _bannersPage(app, request, _stale(), _inviteGroup()),
        );
        expect(find.byTooltip(HomeStrings.composeTooltip), findsOneWidget);
        for (final type in [TextButton, FilledButton, IconButton]) {
          for (final element in find.byType(type).evaluate()) {
            final size = tester.getSize(find.byWidget(element.widget));
            expect(size.width, greaterThanOrEqualTo(44), reason: '$type width');
            expect(
              size.height,
              greaterThanOrEqualTo(44),
              reason: '$type height',
            );
          }
        }

        await _pump(
          tester,
          const Size(390, 844),
          Brightness.dark,
          1.0,
          _mediaPage(292.5),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is Semantics &&
                w.properties.label ==
                    MediaStrings.videoLabel(
                      '${_longName.toLowerCase().replaceAll(' ', '-')}.mp4',
                    ),
          ),
          findsOneWidget,
        );
        expect(find.byTooltip(MediaStrings.saveFile), findsWidgets);
        for (final element in find.byType(IconButton).evaluate()) {
          final size = tester.getSize(find.byWidget(element.widget));
          expect(size.width, greaterThanOrEqualTo(44));
          expect(size.height, greaterThanOrEqualTo(44));
        }
        final fileSize = tester.getSize(find.byType(FileCard).first);
        expect(fileSize.height, greaterThanOrEqualTo(44));
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('keyboard focus reaches controls without overflow', (
    tester,
  ) async {
    final app = _app();
    final request = _request();
    app.debugAddConversation(request);
    await _pump(
      tester,
      const Size(390, 844),
      Brightness.light,
      2.0,
      _bannersPage(app, request, _stale(), _inviteGroup()),
    );
    for (var i = 0; i < 8; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    _expectNoOverflow(tester, 'keyboard traversal');
    expect(FocusManager.instance.primaryFocus, isNotNull);
  });
}
