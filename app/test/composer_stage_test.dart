// The composer's attachment staging: picked files wait on the message bar, a caption is typed in
// the main field, one Send sends them together and only clears on success. Also checks focus after
// sending, the mic/send swap, the hint/caret geometry and the largest text size.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/ids.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/ui/attachments.dart';
import 'package:yappitron/src/ui/chat/composer.dart';
import 'package:yappitron/src/ui/strings/chat.dart';
import 'package:yappitron/src/ui/strings/media.dart';
import 'package:yappitron/src/ui/strings/voice.dart';
import 'package:yappitron/src/ui/theme/glow_send_button.dart';

import 'ui_test_harness.dart';

/// Stands in for the gateway: blob uploads and message posts, with switches to fail either.
class _FakeApi implements ApiClient {
  int _seq = 0;
  int _blob = 0;
  final uploads = <Uint8List>[];
  final posts = <({String conv, Uint8List data, bool notify})>[];
  bool failUploads = false;
  bool failPosts = false;
  int postCalls = 0;
  Completer<void>? postStarted;
  Completer<void>? postGate;

  @override
  Future<String> uploadBlob(String conversationId, Uint8List sealed) async {
    if (failUploads) throw ApiException(500, 'Upload failed');
    uploads.add(sealed);
    return 'blob-${++_blob}';
  }

  @override
  Future<int> postMessage(String id, int kind, Uint8List data, {bool notify = false, int? baseSeq}) async {
    postCalls++;
    if (failPosts) throw ApiException(500, 'Send failed');
    final started = postStarted;
    if (started != null && !started.isCompleted) started.complete();
    final gate = postGate;
    if (gate != null) await gate.future;
    posts.add((conv: id, data: data, notify: notify));
    return ++_seq;
  }

  @override
  Future<void> deleteBlob(String id) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAFElEQVR4nGP4z8DAAMb//0MZBDkA+EkT7YP5CsUAAAAASUVORK5CYII=',
);
final _pdf = Uint8List.fromList(utf8.encode('%PDF-1.4\n% fixture\n'));

ChatMessage _editable(String text) => ChatMessage(
  seq: 7,
  mine: true,
  time: DateTime.now(),
  text: text,
  sender: 'alice',
);

void main() {
  late YapCore core;
  late int alice;
  late int bob;

  setUpAll(() async {
    core = YapCore(await openBackend());
    alice = core.deviceNew('alice/a1');
    bob = core.deviceNew('bob/b1');
  });

  late YapApp app;
  late Conversation conv;
  late _FakeApi api;
  late String convId;

  Future<void> setUpChat({List<ChatMessage>? messages}) async {
    convId = newUuid();
    final gid = uuidBytes(convId);
    core.convCreate(alice, gid);
    final added = core.convAddMembers(alice, gid, [core.keyPackage(bob)]);
    core.convJoin(bob, added.welcome);
    api = _FakeApi();
    app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://127.0.0.1:9');
    app.api = api;
    app.debugSetDevice(alice);
    await app.debugActAs('alice');
    conv = Conversation(id: convId, peer: 'bob', state: ConversationState.joined, messages: messages);
    app.debugAddConversation(conv);
  }

  Map<String, dynamic> readByBob(Uint8List data) {
    final out = core.convDecrypt(bob, uuidBytes(convId), data);
    return jsonDecode(utf8.decode(out.plaintext)) as Map<String, dynamic>;
  }

  Future<({TextEditingController controller, FocusNode focus, List<int> undo, List<int> cancelEdit})> pumpComposer(
    WidgetTester tester, {
    PickFiles? pick,
    Size size = phone,
    double textScale = 1.0,
    ChatMessage? editing,
    VoidCallback? onCancelEdit,
  }) async {
    final controller = TextEditingController();
    final focus = FocusNode();
    final undo = <int>[];
    final cancelEdit = <int>[];
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await pumpAt(
      tester,
      size,
      Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: ChatComposer(
            app: app,
            conversation: conv,
            controller: controller,
            focus: focus,
            enabled: true,
            hint: 'Message bob',
            replyTo: null,
            editing: editing,
            onCancelReply: () {},
            onCancelEdit: () {
              cancelEdit.add(1);
              onCancelEdit?.call();
            },
            onChanged: (_) {},
            onFailed: (_, _) {},
            onSentUndoable: undo.add,
            pickFiles: pick ?? (_) async => const [],
          ),
        ),
      ),
      textScale: textScale,
    );
    return (controller: controller, focus: focus, undo: undo, cancelEdit: cancelEdit);
  }

  Future<void> pickFromMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip(ChatStrings.attachTooltip));
    await tester.pumpAndSettle();
    await tester.tap(find.text(MediaStrings.attachPhotoOrVideo));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> settleSend(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue);
  }

  group('staging attachments on the message bar', () {
    testWidgets('picked files become a tray of chips with removable entries and a Send button', (tester) async {
      await setUpChat();
      final photo = OutgoingFile(name: 'photo.png', mime: 'image/png', bytes: _png, width: 4, height: 4);
      final pdf = OutgoingFile(name: 'report.pdf', mime: 'application/pdf', bytes: _pdf);
      await pumpComposer(tester, pick: (_) async => [photo, pdf]);

      // Empty: the voice mic is there and Send is not.
      expect(find.byTooltip(VoiceStrings.record), findsOneWidget);
      expect(find.byType(GlowSendButton), findsNothing);

      await pickFromMenu(tester);
      expect(find.byType(AttachmentChip), findsNWidgets(2));
      expect(find.text('photo.png'), findsOneWidget);
      expect(find.text('report.pdf'), findsOneWidget);
      // An image has a real thumbnail; the PDF has its kind badge.
      expect(
        find.descendant(of: find.byType(AttachmentChip).first, matching: find.byType(Image)),
        findsOneWidget,
      );
      expect(find.byType(GlowSendButton), findsOneWidget);
      expect(find.byTooltip(VoiceStrings.record), findsNothing);
      expect(find.byTooltip(MediaStrings.removeAttachmentNamed('photo.png')), findsOneWidget);
      expect(find.byTooltip(MediaStrings.removeAttachmentNamed('report.pdf')), findsOneWidget);

      await tester.tap(find.byTooltip(MediaStrings.removeAttachmentNamed('photo.png')));
      await tester.pump();
      expect(find.byType(AttachmentChip), findsOneWidget);
      expect(find.text('photo.png'), findsNothing);
      expect(find.byType(GlowSendButton), findsOneWidget);

      await tester.tap(find.byTooltip(MediaStrings.removeAttachmentNamed('report.pdf')));
      await tester.pump();
      expect(find.byType(AttachmentChip), findsNothing);
      expect(find.byType(GlowSendButton), findsNothing);
      expect(find.byTooltip(VoiceStrings.record), findsOneWidget);
    });

    testWidgets('too many staged files show a plain error and keep the earlier ones', (tester) async {
      await setUpChat();
      final files = [
        for (var i = 0; i < 11; i++)
          OutgoingFile(name: 'f$i.pdf', mime: 'application/pdf', bytes: _pdf),
      ];
      await pumpComposer(tester, pick: (_) async => files);
      await pickFromMenu(tester);
      expect(find.byType(AttachmentChip), findsNothing);
      expect(find.text(ChatStrings.tooManyAttachments), findsOneWidget);
    });

    testWidgets('Send with a caption sends staged files as one message, then clears the tray and text', (tester) async {
      await setUpChat();
      final photo = OutgoingFile(name: 'photo.png', mime: 'image/png', bytes: _png, width: 4, height: 4);
      final pdf = OutgoingFile(name: 'report.pdf', mime: 'application/pdf', bytes: _pdf);
      final h = await pumpComposer(tester, pick: (_) async => [photo, pdf]);
      final fieldElement = tester.element(find.byType(TextField));

      await pickFromMenu(tester);
      // Staging inserts the tray above the field without replacing the field element.
      expect(tester.element(find.byType(TextField)), same(fieldElement));
      await tester.enterText(find.byType(TextField), 'from the trail');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await settleSend(tester);

      expect(api.posts, hasLength(1));
      expect(api.uploads, hasLength(2));
      final payload = readByBob(api.posts.single.data);
      expect(payload['body'], 'from the trail');
      final att = payload['att'] as List;
      expect(att, hasLength(2));
      expect(att.map((a) => (a as Map)['n']), ['photo.png', 'report.pdf']);
      expect(conv.last!.text, 'from the trail');
      expect(conv.last!.attachments, hasLength(2));

      expect(h.controller.text, isEmpty);
      expect(find.byType(AttachmentChip), findsNothing);
      expect(find.text('from the trail'), findsNothing);
      // Clearing the tray removes it above the field; the field element and its focus stay.
      expect(tester.element(find.byType(TextField)), same(fieldElement));
      expect(h.focus.hasFocus, isTrue);
      expect(h.undo, [1]);
    });

    testWidgets('text-only send still works, clears after success and keeps focus', (tester) async {
      await setUpChat();
      final h = await pumpComposer(tester);
      await tester.enterText(find.byType(TextField), 'hello there');
      await tester.pump();
      expect(find.byType(GlowSendButton), findsOneWidget);
      expect(find.byTooltip(VoiceStrings.record), findsNothing);

      await tester.tap(find.byType(GlowSendButton));
      await settleSend(tester);

      expect(api.posts, hasLength(1));
      expect(api.uploads, isEmpty);
      expect(readByBob(api.posts.single.data)['body'], 'hello there');
      expect(conv.last!.text, 'hello there');
      expect(conv.last!.attachments, isEmpty);
      expect(h.controller.text, isEmpty);
      expect(find.byTooltip(VoiceStrings.record), findsOneWidget);
      expect(h.focus.hasFocus, isTrue);
    });

    testWidgets('a failed file send keeps the staged files and caption, shows the error, and can retry', (tester) async {
      await setUpChat();
      api.failUploads = true;
      final pdf = OutgoingFile(name: 'report.pdf', mime: 'application/pdf', bytes: _pdf);
      final h = await pumpComposer(tester, pick: (_) async => [pdf]);

      await pickFromMenu(tester);
      await tester.enterText(find.byType(TextField), 'the report');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await settleSend(tester);

      expect(find.text('Upload failed'), findsOneWidget);
      expect(find.byType(AttachmentChip), findsOneWidget);
      expect(h.controller.text, 'the report');
      expect(h.focus.hasFocus, isTrue);

      api.failUploads = false;
      await tester.tap(find.byType(GlowSendButton));
      await settleSend(tester);
      expect(find.text('Upload failed'), findsNothing);
      expect(find.byType(AttachmentChip), findsNothing);
      expect(h.controller.text, isEmpty);
      expect(conv.last!.attachments, hasLength(1));
    });

    testWidgets('a draft typed during a slow text send is kept after it completes', (tester) async {
      await setUpChat();
      api.postStarted = Completer<void>();
      api.postGate = Completer<void>();
      final h = await pumpComposer(tester);
      await tester.enterText(find.byType(TextField), 'first');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await pumpUntil(tester, () => api.postStarted!.isCompleted);

      // Still in flight: the field stays editable and keeps the new draft.
      await tester.enterText(find.byType(TextField), 'second');
      await tester.pump();
      expect(h.focus.hasFocus, isTrue);
      expect(h.controller.text, 'second');
      expect(tester.widget<PopupMenuButton<AttachKind>>(find.byType(PopupMenuButton<AttachKind>)).enabled, isFalse);

      api.postGate!.complete();
      await settleSend(tester);

      expect(api.posts, hasLength(1));
      expect(readByBob(api.posts.single.data)['body'], 'first');
      expect(h.controller.text, 'second');
      expect(h.focus.hasFocus, isTrue);
      expect(find.byType(GlowSendButton), findsOneWidget);
    });

    testWidgets('a draft typed during a slow file send is kept and the sent staged files clear', (tester) async {
      await setUpChat();
      api.postStarted = Completer<void>();
      api.postGate = Completer<void>();
      final pdf = OutgoingFile(name: 'report.pdf', mime: 'application/pdf', bytes: _pdf);
      final h = await pumpComposer(tester, pick: (_) async => [pdf]);
      await pickFromMenu(tester);
      await tester.enterText(find.byType(TextField), 'caption');
      await tester.pump();
      expect(tester.widget<PopupMenuButton<AttachKind>>(find.byType(PopupMenuButton<AttachKind>)).enabled, isTrue);

      await tester.tap(find.byType(GlowSendButton));
      await pumpUntil(tester, () => api.postStarted!.isCompleted);

      // While the files upload/post, staging is blocked but the main field still takes a new draft.
      await tester.enterText(find.byType(TextField), 'next draft');
      await tester.pump();
      expect(h.focus.hasFocus, isTrue);
      expect(tester.widget<PopupMenuButton<AttachKind>>(find.byType(PopupMenuButton<AttachKind>)).enabled, isFalse);

      api.postGate!.complete();
      await settleSend(tester);

      expect(api.posts, hasLength(1));
      final payload = readByBob(api.posts.single.data);
      expect(payload['body'], 'caption');
      expect(payload['att'], hasLength(1));
      expect(h.controller.text, 'next draft');
      expect(find.byType(AttachmentChip), findsNothing);
      expect(h.focus.hasFocus, isTrue);
      expect(tester.widget<PopupMenuButton<AttachKind>>(find.byType(PopupMenuButton<AttachKind>)).enabled, isTrue);
    });

    testWidgets('text appended during a slow send keeps only the new suffix', (tester) async {
      await setUpChat();
      api.postStarted = Completer<void>();
      api.postGate = Completer<void>();
      final h = await pumpComposer(tester);
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await pumpUntil(tester, () => api.postStarted!.isCompleted);

      // Append while the first send is in flight and try to send again.
      await tester.enterText(find.byType(TextField), 'hello world');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton), warnIfMissed: false);
      await tester.pump();

      api.postGate!.complete();
      await settleSend(tester);

      expect(api.posts, hasLength(1));
      expect(readByBob(api.posts.single.data)['body'], 'hello');
      expect(h.controller.text, ' world');
      expect(h.controller.selection.baseOffset, 6);
      expect(h.controller.selection.extentOffset, 6);
      expect(h.focus.hasFocus, isTrue);
    });

    testWidgets('double Enter during an edit sends one edit', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final original = _editable('typo');
      await setUpChat(messages: [original]);
      api.postStarted = Completer<void>();
      api.postGate = Completer<void>();
      final h = await pumpComposer(tester, editing: original);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'fixed');
      await tester.pump();
      h.controller.selection = TextSelection.collapsed(offset: h.controller.text.length);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpUntil(tester, () => api.postStarted!.isCompleted);
      expect(api.postCalls, 1);

      api.postGate!.complete();
      await settleSend(tester);

      expect(api.postCalls, 1);
      expect(api.posts, hasLength(1));
      final payload = readByBob(api.posts.single.data);
      expect(payload['ctl'], 'edit');
      expect((payload['cd'] as Map)['b'], 'fixed');
      expect(h.controller.text, isEmpty);
      expect(h.cancelEdit, hasLength(1));
      expect(h.focus.hasFocus, isTrue);
    });

    testWidgets('text typed during a slow edit is preserved', (tester) async {
      final original = _editable('typo');
      await setUpChat(messages: [original]);
      api.postStarted = Completer<void>();
      api.postGate = Completer<void>();
      late TextEditingController field;
      final h = await pumpComposer(
        tester,
        editing: original,
        // Like the screen's cancel edit: restore the draft from before the edit began.
        onCancelEdit: () => field.text = 'draft before edit',
      );
      field = h.controller;
      await tester.enterText(find.byType(TextField), 'typo');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await pumpUntil(tester, () => api.postStarted!.isCompleted);

      await tester.enterText(find.byType(TextField), 'typo next draft');
      await tester.pump();
      expect(h.focus.hasFocus, isTrue);
      expect(tester.widget<PopupMenuButton<AttachKind>>(find.byType(PopupMenuButton<AttachKind>)).enabled, isFalse);

      api.postGate!.complete();
      await settleSend(tester);

      expect(api.posts, hasLength(1));
      expect(readByBob(api.posts.single.data)['ctl'], 'edit');
      expect(h.controller.text, ' next draft');
      expect(h.cancelEdit, hasLength(1));
      expect(h.focus.hasFocus, isTrue);
    });

    testWidgets('a stale error clears on a successful edit and keeps focus', (tester) async {
      final original = _editable('typo');
      await setUpChat(messages: [original]);
      api.failPosts = true;
      final h = await pumpComposer(tester, editing: original);
      await tester.enterText(find.byType(TextField), 'fixed');
      await tester.pump();
      await tester.tap(find.byType(GlowSendButton));
      await settleSend(tester);

      expect(find.text(ChatStrings.couldNotSend), findsOneWidget);
      expect(h.controller.text, 'fixed');
      expect(h.cancelEdit, isEmpty);

      api.failPosts = false;
      await tester.tap(find.byType(GlowSendButton));
      await settleSend(tester);

      expect(find.text(ChatStrings.couldNotSend), findsNothing);
      expect(api.posts, hasLength(1));
      expect((readByBob(api.posts.single.data)['cd'] as Map)['b'], 'fixed');
      expect(h.controller.text, isEmpty);
      expect(h.cancelEdit, hasLength(1));
      expect(h.focus.hasFocus, isTrue);
    });

    testWidgets('the hint sits at the same left edge as the caret, and names the field', (tester) async {
      await setUpChat();
      final semantics = tester.ensureSemantics();
      await pumpComposer(tester);

      final hint = find.text('Message bob');
      expect(hint, findsOneWidget);
      final editable = find.byType(EditableText);
      expect(editable, findsOneWidget);
      final hintLeft = tester.getTopLeft(hint).dx;
      final caretBoxLeft = tester.getTopLeft(editable).dx;
      expect(hintLeft, closeTo(caretBoxLeft, 0.01));

      final field = find.byType(TextField);
      expect(tester.getSemantics(field).label, 'Message bob');
      semantics.dispose();
    });

    testWidgets('staged chips and the field hold at 360 px and 200 percent text', (tester) async {
      await setUpChat();
      final files = [
        for (var i = 0; i < 10; i++)
          OutgoingFile(
            name: 'a-rather-long-file-name-$i.pdf',
            mime: 'application/pdf',
            bytes: _pdf,
          ),
      ];
      final h = await pumpComposer(
        tester,
        pick: (_) async => files,
        size: phoneSmall,
        textScale: 2.0,
      );
      await pickFromMenu(tester);
      await tester.enterText(find.byType(TextField), 'caption');
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(AttachmentChip), findsNWidgets(10));
      expect(h.controller.text, 'caption');
      expect(tester.getSize(find.byType(TextField)).height, lessThan(200));
    });
  });
}
