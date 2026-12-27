// The Notifications settings section in each state: hidden where pushes cannot work, not set up on
// the server, blocked by the browser, off and on. The server answer comes from a mocked HTTP client.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/push/push_base.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/ui/home/chat_list.dart';
import 'package:yappitron/src/ui/settings/notifications_section.dart';
import 'package:yappitron/src/ui/strings/notifications.dart';

import 'ui_test_harness.dart';

class _Registrar implements PushRegistrar {
  _Registrar({required this.supported, required this.status});
  @override
  final bool supported;
  final PushPermission status;

  @override
  Future<PushPermission> permission() async => status;
  @override
  Future<PushRegistration?> subscribe(PushConfig cfg) async => null;
  @override
  Future<void> unsubscribe() async {}
  @override
  Stream<String> get onOpenChat => const Stream.empty();
  @override
  Stream<PushRegistration> get onRefresh => const Stream.empty();
}

void main() {
  late YapCore core;
  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  Future<YapApp> appFor({
    required bool supported,
    required bool fcm,
    PushPermission permission = PushPermission.granted,
    bool onHere = false,
  }) async {
    final app = YapApp(core: core, store: MemoryStore(), serverUrl: 'http://push.test');
    // The config is set directly: the section only asks the server when it has none.
    app.push.config = PushServerConfig.fromJson({'web': null, 'fcm': fcm});
    app.push.configLoaded = true;
    app.push.permission = permission;
    app.push.registrar = _Registrar(supported: supported, status: permission);
    await app.device.setPushOnHere(onHere);
    return app;
  }

  /// The section asks the server for its config when it opens; wait for that answer.

  testWidgets('hidden where pushes cannot work here', (tester) async {
    final app = await appFor(supported: false, fcm: true);
    await pumpAt(tester, phone, Scaffold(body: NotificationsSection(app: app)));
    expect(find.text(NotificationsStrings.onHereTitle), findsNothing);
    app.dispose();
  });

  testWidgets('not set up on the server: the switch is disabled', (tester) async {
    final app = await appFor(supported: true, fcm: false);
    await pumpAt(tester, phone, Scaffold(body: NotificationsSection(app: app)));
    expect(find.text(NotificationsStrings.statusNotSetUp), findsOneWidget);
    final sw = tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, NotificationsStrings.onHereTitle));
    expect(sw.onChanged, isNull);
    app.dispose();
  });

  testWidgets('blocked by the browser: a plain status line, switch off', (tester) async {
    final app = await appFor(supported: true, fcm: true, permission: PushPermission.denied);
    await pumpAt(tester, phone, Scaffold(body: NotificationsSection(app: app)));
    expect(find.text(NotificationsStrings.statusBlocked), findsOneWidget);
    final sw = tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, NotificationsStrings.onHereTitle));
    expect(sw.value, isFalse);
    app.dispose();
  });

  for (final on in [false, true]) {
    testWidgets('${on ? "on" : "off"} on this device, at a phone and a desktop width', (tester) async {
      for (final size in const [phone, desktop]) {
        final app = await appFor(supported: true, fcm: true, onHere: on);
        await pumpAt(tester, size, Scaffold(body: NotificationsSection(app: app)));
        expect(find.text(on ? NotificationsStrings.statusOn : NotificationsStrings.statusOff), findsOneWidget);
        expect(find.text(NotificationsStrings.showSenderTitle), findsOneWidget);
        expect(find.text(NotificationsStrings.showSenderHelp), findsOneWidget);
        expect(find.text(NotificationsStrings.privacyNote), findsOneWidget);
        app.dispose();
      }
    });
  }

  testWidgets('ChatList shows dismissible push prompt banner when permission is prompt', (tester) async {
    final app = await appFor(
      supported: true,
      fcm: true,
      permission: PushPermission.prompt,
      onHere: false,
    );
    app.phase = Phase.signedIn;
    app.username = 'alice';
    await pumpAt(
      tester,
      phone,
      ChatList(app: app, selectedId: null, onOpen: (_) {}),
    );
    expect(find.text(NotificationsStrings.promptTitle), findsOneWidget);
    expect(find.text(NotificationsStrings.promptAction), findsOneWidget);
    expect(find.text(NotificationsStrings.promptDismiss), findsOneWidget);

    await tester.tap(find.text(NotificationsStrings.promptDismiss));
    await tester.pump();
    expect(app.device.pushPromptDismissed, isTrue);
    expect(find.text(NotificationsStrings.promptTitle), findsNothing);
    // Advance past ChatList.loadingLimit timer so no pending timer remains.
    await tester.pump(ChatList.loadingLimit);
    await tester.pumpWidget(const SizedBox());
    app.dispose();
  });
}
