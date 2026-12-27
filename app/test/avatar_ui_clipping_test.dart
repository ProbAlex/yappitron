// Widget tests for avatar clipping fixes, semantics preservation, YapAvatarsScope photo rendering,
// responsive call participant avatars, and profile picture settings UI.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/attachments.dart';
import 'package:yappitron/src/ui/call/participant_tile.dart';
import 'package:yappitron/src/ui/chat/composer.dart';
import 'package:yappitron/src/ui/groups/group_avatar.dart';
import 'package:yappitron/src/ui/home/chat_row.dart';
import 'package:yappitron/src/ui/settings/avatar_picker_sheet.dart';
import 'package:yappitron/src/ui/settings/settings_screen.dart';
import 'package:yappitron/src/ui/strings/settings.dart';
import 'package:yappitron/src/ui/theme/widgets.dart';

import 'ui_test_harness.dart';

/// Valid 1x1 opaque blue PNG for image rendering tests.
final Uint8List _valid1x1Png = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x30, 0x9E, 0xF9, 0xFF,
  0x3F, 0x00, 0x05, 0x99, 0x02, 0xCB, 0x14, 0xE5,
  0x3F, 0xFD, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
  0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

/// Corrupt non-image payload to verify clean fallback to the monogram.
final Uint8List _corruptBytes = Uint8List.fromList(const [
  0x00, 0x01, 0x02, 0x03, 0xFF, 0xFE, 0xFD,
]);

/// Collects every [SemanticsNode] in the subtree rooted at [root].
void _collectNodes(SemanticsNode root, List<SemanticsNode> out) {
  out.add(root);
  root.visitChildren((child) {
    _collectNodes(child, out);
    return true;
  });
}

void main() {
  group('ChatRow avatar vertical clearance and semantics', () {
    for (final scale in [0.8, 1.0, 1.5, 2.0]) {
      testWidgets('avatar top is never clipped at ${scale}x text scale', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        await pumpAt(
          tester,
          phone,
          Scaffold(
            body: ListView(
              children: [
                ChatRow(
                  leading: const YapAvatar(name: 'Alice', size: 46),
                  avatarSize: 46,
                  title: 'Alice',
                  preview: 'See you at six',
                  time: '09:30',
                  unread: 2,
                  onTap: () {},
                ),
              ],
            ),
          ),
          textScale: scale,
        );

        expect(tester.takeException(), isNull);
        final rowRect = tester.getRect(find.byType(ChatRow));
        final avatarRect = tester.getRect(find.byType(YapAvatar));
        expect(
          avatarRect.top,
          greaterThanOrEqualTo(rowRect.top + 8.0),
          reason: 'avatar top must clear row top by at least 8dp at ${scale}x',
        );
        expect(
          avatarRect.bottom,
          lessThanOrEqualTo(rowRect.bottom - 8.0),
          reason: 'avatar bottom must clear row bottom by at least 8dp at ${scale}x',
        );
        expect(
          rowRect.height,
          greaterThanOrEqualTo(chatRowHeight),
          reason: 'row height must stay at least chatRowHeight ($chatRowHeight)',
        );
      });
    }

    testWidgets('standard ChatRow exposes button semantics with title and preview', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      var tapped = 0;

      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: ChatRow(
            leading: const YapAvatar(name: 'Alice', size: 46),
            title: 'Alice',
            preview: 'Hello from Alice',
            time: '10:05',
            onTap: () => tapped++,
          ),
        ),
        textScale: 1.0,
      );

      final root = tester.getSemantics(find.byType(ChatRow));
      final nodes = <SemanticsNode>[];
      _collectNodes(root, nodes);
      final buttonNodes = nodes.where((n) {
        final data = n.getSemanticsData();
        return data.flagsCollection.isButton &&
            data.label.contains('Alice') &&
            data.label.contains('Hello from Alice');
      }).toList();
      expect(
        buttonNodes,
        hasLength(1),
        reason: 'Playwright finds ChatRow via a single role="button" matching title and preview',
      );
      final label = buttonNodes.single.getSemanticsData().label;
      expect(label, startsWith('Alice'));
      expect(
        label.startsWith('Alice\nAlice'),
        isFalse,
        reason: 'Leading avatar semantics must be excluded so DM title is not duplicated',
      );

      await tester.tap(find.text('Alice'));
      await tester.pump();
      expect(tapped, 1);
      semantics.dispose();
    });

    testWidgets('group ChatRow with GroupAvatar produces a single merged button whose label starts with group title', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();

      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: ChatRow(
            leading: const GroupAvatar(names: ['alice', 'carol'], size: 32),
            avatarSize: GroupAvatar.widthFor(2, 32),
            title: 'Trio',
            preview: 'Meet at 7',
            time: '11:20',
            onTap: () {},
          ),
        ),
        textScale: 1.0,
      );

      final root = tester.getSemantics(find.byType(ChatRow));
      final nodes = <SemanticsNode>[];
      _collectNodes(root, nodes);
      final buttonNodes = nodes
          .where((n) => n.getSemanticsData().flagsCollection.isButton)
          .toList();
      expect(buttonNodes, hasLength(1));
      final label = buttonNodes.single.getSemanticsData().label;
      expect(
        label,
        startsWith('Trio'),
        reason: 'GroupAvatar member names must not prepend ahead of the group title',
      );
      expect(label, contains('Meet at 7'));
      expect(label, isNot(startsWith('alice')));
      expect(label, isNot(startsWith('carol')));

      semantics.dispose();
    });

    testWidgets('request ChatRow keeps row button semantics with NO nested buttons AND sibling Decline/Accept buttons', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      var rowTaps = 0;
      var declines = 0;
      var accepts = 0;

      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: ChatRow(
            leading: const YapAvatar(name: 'alice', size: 46),
            title: 'alice',
            preview: 'hello bob, it is alice',
            onTap: () => rowTaps++,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Decline alice',
                  icon: const Icon(Icons.close),
                  onPressed: () => declines++,
                ),
                IconButton.filledTonal(
                  tooltip: 'Accept alice',
                  icon: const Icon(Icons.check),
                  onPressed: () => accepts++,
                ),
              ],
            ),
          ),
        ),
        textScale: 1.0,
      );

      final root = tester.getSemantics(find.byType(ChatRow));
      final nodes = <SemanticsNode>[];
      _collectNodes(root, nodes);

      final rowButtons = nodes.where((n) {
        final data = n.getSemanticsData();
        return data.flagsCollection.isButton &&
            data.label.contains('alice') &&
            data.label.contains('hello bob, it is alice');
      }).toList();
      expect(
        rowButtons,
        hasLength(1),
        reason: 'Request row must expose one main button semantics node with title + preview',
      );
      final rowButton = rowButtons.single;
      expect(rowButton.getSemanticsData().label, startsWith('alice'));

      // Verify the row button has ZERO nested button descendants (valid ARIA structure).
      final rowDescendants = <SemanticsNode>[];
      rowButton.visitChildren((child) {
        _collectNodes(child, rowDescendants);
        return true;
      });
      final nestedButtons = rowDescendants
          .where((n) => n.getSemanticsData().flagsCollection.isButton)
          .toList();
      expect(
        nestedButtons,
        isEmpty,
        reason: 'Main row button must have NO nested SemanticsFlag.isButton descendants',
      );

      final declineButtons = nodes.where((n) {
        final data = n.getSemanticsData();
        return data.flagsCollection.isButton &&
            data.tooltip.contains('Decline alice');
      }).toList();
      final acceptButtons = nodes.where((n) {
        final data = n.getSemanticsData();
        return data.flagsCollection.isButton &&
            data.tooltip.contains('Accept alice');
      }).toList();
      expect(declineButtons, hasLength(1));
      expect(acceptButtons, hasLength(1));
      expect(
        rowDescendants.contains(declineButtons.single),
        isFalse,
        reason: 'Decline button must be a sibling outside the row button',
      );
      expect(
        rowDescendants.contains(acceptButtons.single),
        isFalse,
        reason: 'Accept button must be a sibling outside the row button',
      );

      await tester.tap(find.byTooltip('Decline alice'));
      await tester.pump();
      await tester.tap(find.byTooltip('Accept alice'));
      await tester.pump();
      await tester.tap(find.text('hello bob, it is alice'));
      await tester.pump();
      expect(declines, 1);
      expect(accepts, 1);
      expect(rowTaps, 1);

      semantics.dispose();
    });

    test('GroupAvatar.widthFor computes expected overlap widths', () {
      expect(GroupAvatar.widthFor(0, 32), 32.0);
      expect(GroupAvatar.widthFor(1, 32), 32.0);
      expect(GroupAvatar.widthFor(2, 32), closeTo(51.2, 0.01));
      expect(GroupAvatar.widthFor(3, 32), closeTo(70.4, 0.01));
      expect(GroupAvatar.widthFor(5, 32), closeTo(70.4, 0.01));
    });
  });

  group('YapAvatar and YapAvatarsScope', () {
    testWidgets('renders Image when YapAvatarsScope provides bytes and updates reactively', (
      tester,
    ) async {
      final changes = ChangeNotifier();
      addTearDown(changes.dispose);
      Uint8List? aliceBytes;

      await pumpAt(
        tester,
        phone,
        YapAvatarsScope(
          listenable: changes,
          bytesFor: (name) => name == 'alice' ? aliceBytes : null,
          child: const Scaffold(
            body: Center(
              child: YapAvatar(name: 'alice', size: 46),
            ),
          ),
        ),
        textScale: 1.0,
      );

      // Initially no photo: monogram only, no Image widget.
      expect(find.byType(Image), findsNothing);
      expect(find.text('A'), findsOneWidget);

      // Provide photo bytes and notify listeners.
      aliceBytes = _valid1x1Png;
      changes.notifyListeners();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(ClipOval), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('showPhoto: false ignores YapAvatarsScope bytes (prevents group name collision)', (
      tester,
    ) async {
      final changes = ChangeNotifier();
      addTearDown(changes.dispose);

      await pumpAt(
        tester,
        phone,
        YapAvatarsScope(
          listenable: changes,
          bytesFor: (name) => name == 'alice' ? _valid1x1Png : null,
          child: const Scaffold(
            body: Center(
              child: YapAvatar(name: 'alice', size: 36, showPhoto: false),
            ),
          ),
        ),
        textScale: 1.0,
      );

      expect(find.byType(Image), findsNothing);
      expect(find.text('A'), findsOneWidget);
    });

    testWidgets('falls back cleanly to monogram on corrupt image bytes', (
      tester,
    ) async {
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: Center(
            child: YapAvatar(
              name: 'Bob',
              size: 46,
              imageBytes: _corruptBytes,
            ),
          ),
        ),
        textScale: 1.0,
      );

      // Pump to let image decoding fail and hit errorBuilder.
      await tester.pump(const Duration(milliseconds: 100));
      // Monogram stays visible underneath with no broken-image widget.
      expect(find.text('B'), findsOneWidget);
    });

    testWidgets('monogram uses TextScaler.noScaling so 2.0x text never overflows', (
      tester,
    ) async {
      await pumpAt(
        tester,
        phone,
        const Scaffold(
          body: Center(
            child: YapAvatar(name: 'Wanda', size: 32),
          ),
        ),
        textScale: 2.0,
      );

      expect(tester.takeException(), isNull);
      final monogram = tester.widget<Text>(find.text('W'));
      expect(monogram.textScaler, TextScaler.noScaling);
    });
  });

  group('ParticipantTile responsive avatar sizing', () {
    testWidgets('shrinks avatar proportionally inside compact call strip tiles', (
      tester,
    ) async {
      await pumpAt(
        tester,
        phone,
        const Scaffold(
          body: Center(
            child: SizedBox(
              width: 100,
              height: 100,
              child: ParticipantTile(name: 'Alice', speaking: true),
            ),
          ),
        ),
        textScale: 1.0,
      );

      expect(tester.takeException(), isNull);
      final avatar = tester.widget<YapAvatar>(find.byType(YapAvatar));
      // 100dp tile minus 1.5dp border on each side = 97dp inner box -> 97 * 0.48 = 46.56dp.
      expect(avatar.size, closeTo(46.56, 0.1));
    });

    testWidgets('local tile uses avatarUsername photo and fallback placeholder suppresses photo lookup', (
      tester,
    ) async {
      final changes = ChangeNotifier();
      addTearDown(changes.dispose);

      Uint8List? lookup(String name) {
        final lower = name.toLowerCase();
        if (lower == 'alice' || lower == 'participant') return _valid1x1Png;
        return null;
      }

      // Local tile labeled "You" with avatarUsername: 'alice' renders Alice's photo.
      await pumpAt(
        tester,
        phone,
        YapAvatarsScope(
          listenable: changes,
          bytesFor: lookup,
          child: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 180,
                height: 180,
                child: ParticipantTile(
                  name: 'You',
                  avatarUsername: 'alice',
                  showPhoto: true,
                ),
              ),
            ),
          ),
        ),
        textScale: 1.0,
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('You'), findsOneWidget);

      // Unresolved remote tile labeled "Participant" with showPhoto: false does NOT render
      // an unrelated account's photo even when "participant" exists in YapAvatarsScope.
      await pumpAt(
        tester,
        phone,
        YapAvatarsScope(
          listenable: changes,
          bytesFor: lookup,
          child: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 180,
                height: 180,
                child: ParticipantTile(
                  name: 'Participant',
                  avatarUsername: null,
                  showPhoto: false,
                ),
              ),
            ),
          ),
        ),
        textScale: 1.0,
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(Image), findsNothing);
      expect(find.text('P'), findsOneWidget);
    });
  });

  group('SettingsProfileCard and AvatarPickerSheet', () {
    testWidgets('SettingsProfileCard shows camera badge and handles tap when onEditAvatar is set', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      var taps = 0;

      // Without onEditAvatar (backward-compatible).
      await pumpAt(
        tester,
        phone,
        const Scaffold(body: SettingsProfileCard(username: 'alice')),
        textScale: 1.0,
      );
      expect(find.byIcon(Icons.camera_alt_outlined), findsNothing);

      // With onEditAvatar.
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: SettingsProfileCard(
            username: 'alice',
            onEditAvatar: () => taps++,
          ),
        ),
        textScale: 1.0,
      );

      expect(find.byIcon(Icons.camera_alt_outlined), findsOneWidget);
      final buttonFinder = find.bySemanticsLabel(
        SettingsStrings.changeProfilePicture,
      );
      expect(buttonFinder, findsOneWidget);
      await tester.tap(buttonFinder);
      await tester.pump();
      expect(taps, 1);

      semantics.dispose();
    });

    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('AvatarPickerSheet renders without overflow in $mode at 200% text scale', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final changes = ChangeNotifier();
        addTearDown(changes.dispose);
        var hasPhoto = true;

        await pumpAt(
          tester,
          phoneSmall,
          YapAvatarsScope(
            listenable: changes,
            bytesFor: (name) => hasPhoto && name == 'alice' ? _valid1x1Png : null,
            child: Scaffold(
              body: AvatarPickerSheet.custom(
                username: 'alice',
                avatarChanges: changes,
                hasOwnAvatar: () => hasPhoto,
                onSave: (_) async {
                  hasPhoto = true;
                  changes.notifyListeners();
                },
                onRemove: () async {
                  hasPhoto = false;
                  changes.notifyListeners();
                },
              ),
            ),
          ),
          mode: mode,
          textScale: 2.0,
        );

        expect(tester.takeException(), isNull);
        expect(find.text(SettingsStrings.profilePictureTitle), findsOneWidget);
        expect(find.text(SettingsStrings.choosePhoto), findsOneWidget);
        expect(find.text(SettingsStrings.takePhoto), findsOneWidget);
        expect(find.text(SettingsStrings.removePhoto), findsOneWidget);
        expect(find.text(SettingsStrings.done), findsOneWidget);

        // Removing photo hides the Remove photo button reactively.
        await tester.ensureVisible(find.text(SettingsStrings.removePhoto));
        await tester.tap(find.text(SettingsStrings.removePhoto));
        await tester.pumpAndSettle();
        expect(hasPhoto, isFalse);
        expect(find.text(SettingsStrings.removePhoto), findsNothing);
      });
    }

    testWidgets('AvatarPickerSheet shows inline error on save failure', (
      tester,
    ) async {
      final changes = ChangeNotifier();
      addTearDown(changes.dispose);

      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: AvatarPickerSheet.custom(
            username: 'alice',
            avatarChanges: changes,
            hasOwnAvatar: () => false,
            pickBytes: ({required bool camera}) async => _valid1x1Png,
            onSave: (_) async => throw StateError('upload boom'),
            onRemove: () async {},
          ),
        ),
        textScale: 1.0,
      );

      await tester.tap(find.text(SettingsStrings.choosePhoto));
      await tester.pumpAndSettle();
      expect(find.text(SettingsStrings.avatarSaveFailed), findsOneWidget);
    });

    testWidgets('AvatarPickerSheet prevents concurrent picker launches and surfaces ApiException errors', (
      tester,
    ) async {
      final changes = ChangeNotifier();
      addTearDown(changes.dispose);
      var pickCalls = 0;
      final gate = Completer<Uint8List?>();

      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: AvatarPickerSheet.custom(
            username: 'alice',
            avatarChanges: changes,
            hasOwnAvatar: () => false,
            pickBytes: ({required bool camera}) {
              pickCalls++;
              return gate.future;
            },
            onSave: (_) async {},
            onRemove: () async {},
          ),
        ),
        textScale: 1.0,
      );

      // Two rapid taps while the picker is still pending launch only once.
      await tester.tap(find.text(SettingsStrings.choosePhoto));
      await tester.tap(find.text(SettingsStrings.choosePhoto));
      await tester.pump();
      expect(pickCalls, 1);

      gate.completeError(ApiException(0, SettingsStrings.avatarTooLarge));
      await tester.pumpAndSettle();
      expect(find.text(SettingsStrings.avatarTooLarge), findsOneWidget);
    });
  });

  group('ChatComposer edit mode attachment guard', () {
    testWidgets('disables _PlusButton when editing != null', (tester) async {
      final controller = TextEditingController(text: 'edited');
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      final conv = Conversation(
        id: 'conv-1',
        peer: 'bob',
        state: ConversationState.joined,
      );
      final editable = ChatMessage(
        seq: 1,
        mine: true,
        time: DateTime.now(),
        text: 'original',
        sender: 'alice',
      );

      Widget buildComposer({ChatMessage? editing}) => Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: ChatComposer(
            app: _StubComposerApp(),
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
            pickFiles: (_) async => const [],
          ),
        ),
      );

      await pumpAt(tester, phone, buildComposer(editing: null), textScale: 1.0);
      expect(
        tester
            .widget<PopupMenuButton<AttachKind>>(
              find.byType(PopupMenuButton<AttachKind>),
            )
            .enabled,
        isTrue,
      );

      await pumpAt(tester, phone, buildComposer(editing: editable), textScale: 1.0);
      expect(
        tester
            .widget<PopupMenuButton<AttachKind>>(
              find.byType(PopupMenuButton<AttachKind>),
            )
            .enabled,
        isFalse,
      );
    });
  });
}

class _StubComposerApp extends Fake implements YapApp {}
