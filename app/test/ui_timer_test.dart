// The disappearing-message chip in the chat header, and the timer row of the chat settings sheet.
// The sheet shows the agreed timer; choosing another one needs the core and a server, so it is
// tested end to end in e2e_native_test.dart.

import 'package:flutter_test/flutter_test.dart';

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings.dart';
import 'package:yappitron/src/ui/chat/timer_chip.dart';
import 'package:yappitron/src/ui/settings/chat_settings_sheet.dart';
import 'package:yappitron/src/ui/settings/settings_widgets.dart';

import 'ui_test_harness.dart';

class _NoCore implements CoreBackend {
  @override
  Uint8List call(Uint8List request) => throw StateError('no core in this test');

  @override
  Future<Uint8List> callAsync(Uint8List request) async => call(request);
}

YapApp _app() => YapApp(core: YapCore(_NoCore()), store: MemoryStore(), serverUrl: 'http://127.0.0.1:1');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a chat with a timer shows a clock chip with its name', (tester) async {
    await pumpAt(
      tester,
      phone,
      Scaffold(
        appBar: AppBar(title: const ChatTimerTitle(name: 'bob', seconds: 86400)),
      ),
    );
    expect(find.text('bob'), findsOneWidget);
    expect(find.text('1 day'), findsOneWidget);
    expect(find.byIcon(Icons.schedule), findsOneWidget);
    expect(find.byTooltip('Messages disappear after 1 day'), findsOneWidget);
  });

  testWidgets('a chat without a timer shows just its name', (tester) async {
    await pumpAt(
      tester,
      phone,
      Scaffold(
        appBar: AppBar(title: const ChatTimerTitle(name: 'bob', seconds: 0)),
      ),
    );
    expect(find.text('bob'), findsOneWidget);
    expect(find.byIcon(Icons.schedule), findsNothing);
  });

  testWidgets('the chat settings sheet offers off, 1 hour, 1 day, 1 week and 4 weeks, and shows the agreed one', (
    tester,
  ) async {
    final app = _app();
    final c = Conversation(id: 'c1', peer: 'bob', state: ConversationState.joined);
    applyTimerControlForTest(c, 4, 604800);
    await pumpAt(
      tester,
      phone,
      Scaffold(
        body: ChatSettingsSheet(app: app, conversation: c),
      ),
    );
    expect(find.text('Disappearing messages'), findsOneWidget);
    expect(find.text('1 week'), findsOneWidget, reason: 'the agreed timer is what the row shows');
    final tile = tester.widget<ChoiceTile<int>>(find.byType(ChoiceTile<int>));
    expect([for (final o in tile.options) o.label], ['Off', '1 hour', '1 day', '1 week', '4 weeks']);
    expect(tile.value, 604800);
  });

  testWidgets('the default for new chats is a setting, and the sheet follows it when no timer is agreed', (
    tester,
  ) async {
    final app = _app();
    app.settings = AppSettings(disappearAfterSeconds: 3600);
    final c = Conversation(id: 'c2', peer: 'ana', state: ConversationState.joined);
    await pumpAt(
      tester,
      phone,
      Scaffold(
        body: ChatSettingsSheet(app: app, conversation: c),
      ),
    );
    expect(find.text('1 hour'), findsOneWidget);
  });
}

void applyTimerControlForTest(Conversation c, int seq, int seconds) {
  c.timerSeconds = seconds;
  c.timerSeq = seq;
}
