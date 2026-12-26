// Widget tests for store-launch compliance & polish (Section 6E):
// 1. Fresh-install AuthScreen Terms gate (Guideline 1.2)
// 2. showReportSheet moderation flow & entry points (messageMenu, requestMenu, chatActions, RequestBar)
// 3. NotificationsSection phone navigation (SliverAppBar + back button)
// 4. SecuritySection platform compliance (Guideline 2.3.10: no Android copy on iOS)
// 5. AppLockGate overlay & semantic/focus isolation
// 6. CallScreen cached dark theme & mobile controls (speakerphone, flip camera)
// 7. PushOpenHandler duplicate guard & iPad two-pane selection
// 8. _SearchSheet Unicode case-folding safety (Turkish 'İ')
// 9. AboutSection version fallback & legal/support links

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/calls/call_media.dart';
import 'package:yappitron/src/core/backend.dart';
import 'package:yappitron/src/core/yap_core.dart';
import 'package:yappitron/src/data/local_store.dart';
import 'package:yappitron/src/push/push_base.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/state/call_session.dart';
import 'package:yappitron/src/state/models.dart';
import 'package:yappitron/src/state/settings_device.dart';
import 'package:yappitron/src/ui/auth_screen.dart';
import 'package:yappitron/src/ui/call/call_picker.dart' show yapNavigatorKey;
import 'package:yappitron/src/ui/call/call_screen.dart';
import 'package:yappitron/src/ui/chat/chat_banners.dart';
import 'package:yappitron/src/ui/chat/chat_extras.dart';
import 'package:yappitron/src/ui/chat/message_menu.dart';
import 'package:yappitron/src/ui/chat_screen.dart';
import 'package:yappitron/src/ui/home/chat_actions_ui.dart';
import 'package:yappitron/src/ui/home_screen.dart';
import 'package:yappitron/src/ui/moderation/report_sheet.dart';
import 'package:yappitron/src/ui/push_open.dart';
import 'package:yappitron/src/ui/settings/about_section.dart';
import 'package:yappitron/src/ui/settings/app_lock.dart';
import 'package:yappitron/src/ui/settings/security_section.dart';
import 'package:yappitron/src/ui/settings/settings_screen.dart';
import 'package:yappitron/src/ui/strings/auth.dart';
import 'package:yappitron/src/ui/strings/home.dart';
import 'package:yappitron/src/ui/strings/moderation.dart';
import 'package:yappitron/src/ui/strings/settings.dart';
import 'package:yappitron/src/ui/theme/theme.dart';
import 'package:yappitron/src/ui/widgets/action_menu.dart';

import 'calls_fakes.dart';

typedef _ReportRecord = ({
  String reason,
  String? targetUsername,
  String? conversationId,
  int? messageSeq,
  String? details,
  String? excerpt,
});

class _FakeStoreApi implements ApiClient {
  final List<({String purpose, String email})> requestedCodes = [];
  final List<_ReportRecord> reports = [];
  final List<String> blocked = [];

  @override
  Uri get base => Uri.parse('https://yap.test');

  @override
  String? token;

  @override
  Future<void> requestCode(String purpose, String email) async {
    requestedCodes.add((purpose: purpose, email: email));
  }

  @override
  Future<String> submitReport({
    required String reason,
    String? targetUsername,
    String? conversationId,
    int? messageSeq,
    String? details,
    String? excerpt,
  }) async {
    reports.add((
      reason: reason,
      targetUsername: targetUsername,
      conversationId: conversationId,
      messageSeq: messageSeq,
      details: details,
      excerpt: excerpt,
    ));
    return 'report-${reports.length}';
  }

  @override
  Future<void> block(String username) async {
    if (!blocked.contains(username)) blocked.add(username);
  }

  @override
  Future<List<String>> blocks() async => List.of(blocked);

  @override
  Future<String?> callActive(String conversationId) async => null;

  @override
  Future<Map<String, dynamic>> callsConfig() async => {'enabled': false};

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRegistrar implements PushRegistrar {
  _FakeRegistrar({this.supported = true, this.status = PushPermission.granted});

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

class _PushCountingObserver extends NavigatorObserver {
  int pushCount = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushCount++;
    super.didPush(route, previousRoute);
  }
}

void main() {
  late YapCore core;

  setUpAll(() async {
    core = YapCore(await openBackend());
  });

  YapApp makeApp({
    MemoryStore? store,
    _FakeStoreApi? api,
    Phase phase = Phase.signedIn,
    String username = 'alice',
  }) {
    final app = YapApp(
      core: core,
      store: store ?? MemoryStore(),
      serverUrl: 'https://yap.test',
      deviceLabel: 'Test device',
    );
    app.api = api ?? _FakeStoreApi();
    app.phase = phase;
    app.username = username;
    app.debugSetLocalKey(Uint8List.fromList(List.generate(32, (i) => i + 7)));
    return app;
  }

  void setViewport(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> pumpThemed(
    WidgetTester tester,
    Widget home, {
    Size size = const Size(390, 844),
    GlobalKey<NavigatorState>? navigatorKey,
    List<NavigatorObserver> observers = const [],
    TransitionBuilder? builder,
    bool disableAnimations = false,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData.fromView(tester.view).copyWith(
          disableAnimations: disableAnimations,
        ),
        child: MaterialApp(
          navigatorKey: navigatorKey,
          navigatorObservers: observers,
          theme: yapThemeFor(Brightness.light, 'tidepool'),
          builder: builder,
          home: home,
        ),
      ),
    );
    await tester.pump();
  }

  // ---------------------------------------------------------------------------
  // 1. Fresh-install AuthScreen Terms gate (Guideline 1.2)
  // ---------------------------------------------------------------------------
  group('AuthScreen Terms gate', () {
    testWidgets(
      'starts unchecked, disables Log in & signup Send code until checked, and persists acceptance',
      (tester) async {
        final store = MemoryStore();
        final api = _FakeStoreApi();
        final app = makeApp(store: store, api: api, phase: Phase.signedOut);
        addTearDown(app.dispose);

        expect(app.device.termsAccepted, isFalse);

        await pumpThemed(
          tester,
          AuthScreen(app: app),
          disableAnimations: true,
        );

        // Login step: checkbox unchecked, Log in button disabled.
        Checkbox checkbox() => tester.widget<Checkbox>(find.byType(Checkbox));
        FilledButton primaryButton(String label) => tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, label),
        );

        expect(checkbox().value, isFalse);
        expect(primaryButton(AuthStrings.logIn).onPressed, isNull);

        // Keyboard submit on password field while unchecked is blocked with inline error.
        await tester.enterText(
          find.widgetWithText(TextField, AuthStrings.password),
          'supersecret123',
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(find.text(AuthStrings.acceptTermsRequired), findsOneWidget);
        expect(app.device.termsAccepted, isFalse);

        // Checking the Terms box enables Log in and clears the required error.
        await tester.tap(find.byType(Checkbox));
        await tester.pump();
        expect(checkbox().value, isTrue);
        expect(primaryButton(AuthStrings.logIn).onPressed, isNotNull);
        expect(find.text(AuthStrings.acceptTermsRequired), findsNothing);

        // Uncheck again before navigating to Signup email step to test signup gating.
        await tester.tap(find.byType(Checkbox));
        await tester.pump();
        expect(checkbox().value, isFalse);

        await tester.ensureVisible(find.text(AuthStrings.createAccount));
        await tester.tap(find.text(AuthStrings.createAccount));
        await tester.pump();

        // Signup email step: Terms checkbox unchecked and Send code disabled.
        expect(checkbox().value, isFalse);
        expect(primaryButton(AuthStrings.sendCode).onPressed, isNull);

        await tester.enterText(
          find.widgetWithText(TextField, AuthStrings.emailAddress),
          'alice@example.com',
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(find.text(AuthStrings.acceptTermsRequired), findsOneWidget);
        expect(api.requestedCodes, isEmpty);
        expect(app.device.termsAccepted, isFalse);

        // Checking Terms enables Send code, submits, and persists app.device.termsAccepted == true.
        await tester.tap(find.byType(Checkbox));
        await tester.pump();
        expect(primaryButton(AuthStrings.sendCode).onPressed, isNotNull);

        await tester.tap(find.widgetWithText(FilledButton, AuthStrings.sendCode));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(api.requestedCodes, [(purpose: 'signup', email: 'alice@example.com')]);
        expect(app.device.termsAccepted, isTrue);

        // Confirm persistence in store by reloading a fresh DeviceSettings instance.
        final reloaded = DeviceSettings(
          store: store,
          derive: (secret, label) => core.deriveKey(secret, label),
          kdfSlow: (secret, salt) => core.kdfSlow(secret, salt),
        );
        await reloaded.load();
        expect(reloaded.termsAccepted, isTrue);
        reloaded.dispose();
        expect(tester.takeException(), isNull);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 2. showReportSheet moderation flow & entry points
  // ---------------------------------------------------------------------------
  group('Moderation reporting', () {
    testWidgets(
      'showReportSheet submits chosen reason, excerpt, details, optional block and shows confirmation SnackBar',
      (tester) async {
        final api = _FakeStoreApi();
        final app = makeApp(api: api);
        addTearDown(app.dispose);

        await pumpThemed(
          tester,
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showReportSheet(
                    context,
                    app,
                    targetUsername: 'bob',
                    conversationId: 'conv-1',
                    messageSeq: 42,
                    messagePreview: 'You are terrible',
                  ),
                  child: const Text('Open report'),
                ),
              ),
            ),
          ),
          size: const Size(390, 900),
        );

        await tester.tap(find.text('Open report'));
        await tester.pumpAndSettle();

        // Submit disabled until a reason is chosen.
        FilledButton submitButton() => tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, ModerationStrings.submitAction),
        );
        expect(submitButton().onPressed, isNull);

        // Excerpt and Also block checkboxes default to checked.
        final includeBox = find.widgetWithText(
          CheckboxListTile,
          ModerationStrings.includeMessage,
        );
        final blockBox = find.widgetWithText(
          CheckboxListTile,
          ModerationStrings.alsoBlock('bob'),
        );
        expect(tester.widget<CheckboxListTile>(includeBox).value, isTrue);
        expect(tester.widget<CheckboxListTile>(blockBox).value, isTrue);

        // Choose harassment and enter details.
        await tester.tap(find.text('Harassment or abuse'));
        await tester.pump();
        expect(submitButton().onPressed, isNotNull);

        await tester.ensureVisible(find.byType(TextField));
        await tester.enterText(find.byType(TextField), 'Repeated abusive messages');
        await tester.pump();

        await tester.ensureVisible(
          find.widgetWithText(FilledButton, ModerationStrings.submitAction),
        );
        await tester.tap(
          find.widgetWithText(FilledButton, ModerationStrings.submitAction),
        );
        await tester.pumpAndSettle();

        expect(api.reports, hasLength(1));
        expect(api.reports.single.reason, 'harassment');
        expect(api.reports.single.targetUsername, 'bob');
        expect(api.reports.single.conversationId, 'conv-1');
        expect(api.reports.single.messageSeq, 42);
        expect(api.reports.single.details, 'Repeated abusive messages');
        expect(api.reports.single.excerpt, 'You are terrible');
        expect(api.blocked, ['bob']);
        expect(app.isBlocked('bob'), isTrue);
        expect(
          find.text('Report sent. We review reports within 24 hours.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'showReportSheet omits excerpt and skips blocking when both checkboxes are unchecked',
      (tester) async {
        final api = _FakeStoreApi();
        final app = makeApp(api: api);
        addTearDown(app.dispose);

        await pumpThemed(
          tester,
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showReportSheet(
                    context,
                    app,
                    targetUsername: 'mallory',
                    conversationId: 'conv-2',
                    messageSeq: 7,
                    messagePreview: 'Sensitive preview text',
                  ),
                  child: const Text('Open report'),
                ),
              ),
            ),
          ),
          size: const Size(390, 900),
        );

        await tester.tap(find.text('Open report'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Child safety or exploitation'));
        await tester.pump();

        final includeBox = find.widgetWithText(
          CheckboxListTile,
          ModerationStrings.includeMessage,
        );
        await tester.ensureVisible(includeBox);
        await tester.tap(includeBox);
        await tester.pump();

        final blockBox = find.widgetWithText(
          CheckboxListTile,
          ModerationStrings.alsoBlock('mallory'),
        );
        await tester.ensureVisible(blockBox);
        await tester.tap(blockBox);
        await tester.pump();

        await tester.ensureVisible(
          find.widgetWithText(FilledButton, ModerationStrings.submitAction),
        );
        await tester.tap(
          find.widgetWithText(FilledButton, ModerationStrings.submitAction),
        );
        await tester.pumpAndSettle();

        expect(api.reports, hasLength(1));
        expect(api.reports.single.reason, 'csae');
        expect(api.reports.single.excerpt, isNull);
        expect(api.reports.single.details, isNull);
        expect(api.blocked, isEmpty);
        expect(app.isBlocked('mallory'), isFalse);
        expect(
          find.text(ModerationStrings.reportSent),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Report entry exists in messageMenu (!mine), requestMenu, chatActions (DM), and RequestBar',
      (tester) async {
        final app = makeApp();
        addTearDown(app.dispose);

        final dm = Conversation(
          id: 'dm-1',
          peer: 'bob',
          state: ConversationState.joined,
        );
        final request = Conversation(
          id: 'req-1',
          peer: 'carol',
          state: ConversationState.invited,
        );
        final group = Conversation(
          id: 'grp-1',
          peer: 'bob, carol',
          kind: 'group',
          state: ConversationState.joined,
        );
        final incoming = ChatMessage(
          seq: 1,
          mine: false,
          time: DateTime(2026, 12, 26, 12),
          text: 'hello',
          sender: 'bob',
        );
        final outgoing = ChatMessage(
          seq: 2,
          mine: true,
          time: DateTime(2026, 12, 26, 12, 1),
          text: 'hi',
          sender: 'alice',
        );

        late List<YapMenuEntry> incomingEntries;
        late List<YapMenuEntry> outgoingEntries;
        late List<YapMenuEntry> reqEntries;
        late List<YapMenuEntry> dmMenuEntries;
        late List<YapMenuEntry> groupMenuEntries;

        await pumpThemed(
          tester,
          Scaffold(
            body: Builder(
              builder: (context) {
                incomingEntries = messageMenu(context, app, dm, incoming);
                outgoingEntries = messageMenu(context, app, dm, outgoing);
                reqEntries = requestMenu(context, app, request);
                dmMenuEntries = chatActions(context, app, dm).menu;
                groupMenuEntries = chatActions(context, app, group).menu;
                return RequestBar(app: app, conversation: request);
              },
            ),
          ),
        );

        bool hasReport(List<YapMenuEntry> entries) => entries.any(
          (e) => e is YapMenuAction && e.label == ModerationStrings.reportAction,
        );

        expect(hasReport(incomingEntries), isTrue);
        expect(hasReport(outgoingEntries), isFalse);
        expect(hasReport(reqEntries), isTrue);
        expect(hasReport(dmMenuEntries), isTrue);
        expect(hasReport(groupMenuEntries), isFalse);
        expect(find.text(ModerationStrings.reportAction), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 3. NotificationsSection phone navigation (iOS users never trapped)
  // ---------------------------------------------------------------------------
  group('NotificationsSection phone navigation', () {
    testWidgets(
      'renders SliverAppBar title and BackButton when pushed on phone width (390x844)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final app = makeApp();
        addTearDown(app.dispose);
        app.push.config = PushServerConfig.fromJson({'web': null, 'fcm': true});
        app.push.configLoaded = true;
        app.push.permission = PushPermission.granted;
        app.push.registrar = _FakeRegistrar(
          supported: true,
          status: PushPermission.granted,
        );

        final section = settingsSectionById('notifications')!;
        final navKey = GlobalKey<NavigatorState>();

        await pumpThemed(
          tester,
          const Scaffold(body: Center(child: Text('Settings Root'))),
          size: const Size(390, 844),
          navigatorKey: navKey,
        );

        unawaited(
          navKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: sectionBody(app, section, largeTitle: 'Notifications'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(SliverAppBar), findsOneWidget);
        expect(find.text('Notifications'), findsWidgets);
        expect(find.byType(BackButton), findsOneWidget);

        // Tapping BackButton pops cleanly back to root.
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(find.text('Settings Root'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 4. SecuritySection platform compliance (Guideline 2.3.10)
  // ---------------------------------------------------------------------------
  group('SecuritySection platform compliance', () {
    testWidgets(
      'hides screenshot toggle and omits any Android reference on iOS',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final app = makeApp();
        addTearDown(app.dispose);

        await pumpThemed(
          tester,
          Scaffold(body: SecuritySection(app: app)),
          size: const Size(390, 1200),
        );

        expect(find.text(SettingsStrings.hideSwitcherTitle), findsOneWidget);
        expect(find.text(SettingsStrings.noCaptureTitle), findsNothing);
        expect(
          find.textContaining(RegExp('android', caseSensitive: false)),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'shows Block screenshots without "(Android)" label on Android',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final app = makeApp();
        addTearDown(app.dispose);

        await pumpThemed(
          tester,
          Scaffold(body: SecuritySection(app: app)),
          size: const Size(390, 1200),
        );

        expect(find.text('Block screenshots'), findsOneWidget);
        expect(
          find.textContaining(RegExp('android', caseSensitive: false)),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 5. AppLockGate overlay & isolation
  // ---------------------------------------------------------------------------
  group('AppLockGate overlay & isolation', () {
    testWidgets(
      'renders lock screen inside Overlay, isolates underlying child semantics & focus, and unlocks cleanly',
      (tester) async {
        final app = makeApp();
        addTearDown(app.dispose);
        await app.device.setPin('2468');

        const childKey = ValueKey('protected-child');
        await pumpThemed(
          tester,
          const Scaffold(
            body: Center(child: Text('Private chats', key: childKey)),
          ),
          builder: (context, child) => AppLockGate(app: app, child: child!),
        );
        await tester.pump(const Duration(milliseconds: 50));

        expect(tester.takeException(), isNull);
        expect(find.text(SettingsStrings.lockEnterPin), findsOneWidget);

        // PIN field has an Overlay ancestor above Navigator so selection never throws.
        final pinField = find.byType(TextField);
        expect(Overlay.maybeOf(tester.element(pinField)), isNotNull);

        // Underlying child is wrapped in ExcludeSemantics(excluding: true) and ExcludeFocus(excluding: true).
        final excludeSemanticsLocked = tester.widgetList<ExcludeSemantics>(
          find.ancestor(of: find.byKey(childKey), matching: find.byType(ExcludeSemantics)),
        );
        expect(excludeSemanticsLocked.any((w) => w.excluding), isTrue);

        final excludeFocusLocked = tester.widgetList<ExcludeFocus>(
          find.ancestor(of: find.byKey(childKey), matching: find.byType(ExcludeFocus)),
        );
        expect(excludeFocusLocked.any((w) => w.excluding), isTrue);

        // Unlock with the correct PIN.
        await tester.enterText(pinField, '2468');
        await tester.tap(find.text(SettingsStrings.unlock));
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text(SettingsStrings.lockEnterPin), findsNothing);
        final excludeSemanticsUnlocked = tester.widgetList<ExcludeSemantics>(
          find.ancestor(of: find.byKey(childKey), matching: find.byType(ExcludeSemantics)),
        );
        expect(excludeSemanticsUnlocked.every((w) => !w.excluding), isTrue);

        final excludeFocusUnlocked = tester.widgetList<ExcludeFocus>(
          find.ancestor(of: find.byKey(childKey), matching: find.byType(ExcludeFocus)),
        );
        expect(excludeFocusUnlocked.every((w) => !w.excluding), isTrue);

        expect(tester.takeException(), isNull);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 6. CallScreen caching & mobile controls
  // ---------------------------------------------------------------------------
  group('CallScreen caching & mobile controls', () {
    testWidgets(
      'renders speakerphone toggle and flip-camera button on Android and reuses cached dark ThemeData',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final app = makeApp();
        addTearDown(app.dispose);
        final media = FakeCallMedia()
          ..canSwitchCameraValue = true
          ..peerList = [
            CallPeer(identity: 'me-device', isLocal: true, micOn: true),
          ];
        final session = CallSession(
          conversationId: 'c1',
          callId: 'AAAAAAAAAAAAAAAAAAAAAA',
          callIdBytes: Uint8List(16),
          groupId: Uint8List(16),
          startedByMe: true,
          media: media,
        )
          ..state = CallState.connected
          ..camera = true;
        app.calls.session = session;

        final sem = tester.ensureSemantics();
        try {
          await pumpThemed(
            tester,
            ListenableBuilder(
              listenable: app,
              builder: (context, _) =>
                  CallScreen(app: app, session: session, title: 'Bea'),
            ),
            size: const Size(390, 844),
          );

          expect(find.bySemanticsLabel('Turn on speaker'), findsOneWidget);
          expect(find.bySemanticsLabel('Flip camera'), findsOneWidget);

          Theme callTheme() => tester.widget<Theme>(
            find
                .descendant(
                  of: find.byType(CallScreen),
                  matching: find.byType(Theme),
                )
                .first,
          );

          final themeBefore = callTheme().data;
          expect(
            identical(themeBefore, yapThemeFor(Brightness.dark, 'tidepool')),
            isTrue,
          );

          // Tap speakerphone and flip-camera controls.
          await tester.tap(find.bySemanticsLabel('Turn on speaker'));
          await tester.pump();
          expect(media.log, contains('speaker:true'));
          expect(session.speakerphone, isTrue);
          expect(find.bySemanticsLabel('Switch to earpiece'), findsOneWidget);

          await tester.tap(find.bySemanticsLabel('Flip camera'));
          await tester.pump();
          expect(media.log, contains('switchCamera'));

          // Trigger a rebuild and verify the exact same cached ThemeData instance is reused.
          app.notifyListeners();
          await tester.pump();
          final themeAfter = callTheme().data;
          expect(identical(themeBefore, themeAfter), isTrue);
          expect(tester.takeException(), isNull);
        } finally {
          sem.dispose();
        }
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 7. PushOpenHandler duplicate guard & iPad two-pane selection
  // ---------------------------------------------------------------------------
  group('PushOpenHandler navigation', () {
    testWidgets(
      'does not push a duplicate ChatScreen when app.openConversationId == id',
      (tester) async {
        final app = makeApp();
        final conv = Conversation(
          id: 'conv-open',
          peer: 'bob',
          state: ConversationState.joined,
        );
        final otherConv = Conversation(
          id: 'conv-other',
          peer: 'carol',
          state: ConversationState.joined,
        );
        app.debugAddConversation(conv);
        app.debugAddConversation(otherConv);

        final observer = _PushCountingObserver();
        await pumpThemed(
          tester,
          PushOpenHandler(
            app: app,
            child: ChatScreen(app: app, conversationId: conv.id),
          ),
          size: const Size(390, 844),
          navigatorKey: yapNavigatorKey,
          observers: [observer],
        );
        // Let ChatScreen's receipt timer settle cleanly.
        await tester.pump(const Duration(seconds: 2));

        expect(app.openConversationId, conv.id);
        final pushesBefore = observer.pushCount;

        // Same conversation: duplicate guard prevents pushing a second ChatScreen.
        app.push.pendingOpen.value = conv.id;
        tester.binding.scheduleFrame();
        await tester.pump();
        await tester.pump();

        expect(app.push.pendingOpen.value, isNull);
        expect(observer.pushCount, pushesBefore);
        expect(find.byType(ChatScreen), findsOneWidget);

        // Different conversation: PushOpenHandler pushes normally.
        app.push.pendingOpen.value = otherConv.id;
        tester.binding.scheduleFrame();
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));

        expect(app.push.pendingOpen.value, isNull);
        expect(observer.pushCount, pushesBefore + 1);
        expect(app.openConversationId, otherConv.id);

        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'selects conversation in HomeScreen two-pane detail pane on iPad (1024x768) without pushing',
      (tester) async {
        final app = makeApp();
        final conv = Conversation(
          id: 'conv-ipad',
          peer: 'bob',
          state: ConversationState.joined,
          messages: [
            ChatMessage(
              seq: 1,
              mine: false,
              time: DateTime(2026, 12, 26, 10),
              text: 'Hello from iPad test',
              sender: 'bob',
            ),
          ],
        );
        app.debugAddConversation(conv);

        final observer = _PushCountingObserver();
        await pumpThemed(
          tester,
          PushOpenHandler(
            app: app,
            child: HomeScreen(app: app),
          ),
          size: const Size(1024, 768),
          navigatorKey: yapNavigatorKey,
          observers: [observer],
        );
        await tester.pump();

        expect(find.text(HomeStrings.selectChat), findsOneWidget);
        expect(find.byType(ChatScreen), findsNothing);
        final pushesBefore = observer.pushCount;

        app.push.pendingOpen.value = conv.id;
        // PushOpenHandler defers navigation via addPostFrameCallback; schedule a frame to flush it.
        tester.binding.scheduleFrame();
        await tester.pump();
        await tester.pump();
        // Let ChatScreen's receipt timer settle cleanly.
        await tester.pump(const Duration(seconds: 2));

        expect(app.push.pendingOpen.value, isNull);
        expect(observer.pushCount, pushesBefore);
        expect(yapNavigatorKey.currentState?.canPop(), isFalse);

        final chatFinder = find.byType(ChatScreen);
        expect(chatFinder, findsOneWidget);
        final chatWidget = tester.widget<ChatScreen>(chatFinder);
        expect(chatWidget.conversationId, conv.id);
        expect(chatWidget.embedded, isTrue);
        expect(app.openConversationId, conv.id);

        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
        expect(tester.takeException(), isNull);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 8. _SearchSheet Unicode case-folding safety
  // ---------------------------------------------------------------------------
  group('_SearchSheet Unicode case-folding safety', () {
    testWidgets(
      'searching for Turkish İ and text containing İ highlights without RangeError',
      (tester) async {
        final app = makeApp();
        addTearDown(app.dispose);
        final conv = Conversation(
          id: 'conv-unicode',
          peer: 'bob',
          state: ConversationState.joined,
          messages: [
            ChatMessage(
              seq: 1,
              mine: false,
              time: DateTime(2026, 12, 26, 9),
              text: 'İstanbul coffee',
              sender: 'bob',
            ),
            ChatMessage(
              seq: 2,
              mine: false,
              time: DateTime(2026, 12, 26, 9, 1),
              text: 'Meet in İZMİR',
              sender: 'bob',
            ),
          ],
        );
        app.debugAddConversation(conv);

        await pumpThemed(
          tester,
          Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showChatSearch(context, app, conv),
                  child: const Text('Open search'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open search'));
        await tester.pumpAndSettle();

        // Search directly for 'İ'.
        await tester.enterText(find.byType(TextField), 'İ');
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(ListTile), findsNWidgets(2));

        // Search for substring after 'İ' (whose lowercased index exceeds original string length).
        await tester.enterText(find.byType(TextField), 'coffee');
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(ListTile), findsOneWidget);

        // Search for lowercase 'istanbul' matching 'İstanbul coffee' via toLowerCase fallback.
        await tester.enterText(find.byType(TextField), 'istanbul');
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(ListTile), findsOneWidget);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // 9. AboutSection legal & support links
  // ---------------------------------------------------------------------------
  group('AboutSection legal & support links', () {
    testWidgets(
      'renders version fallback without MissingPluginException and displays all legal & support rows',
      (tester) async {
        final app = makeApp();
        addTearDown(app.dispose);

        await pumpThemed(
          tester,
          Scaffold(body: AboutSection(app: app)),
          size: const Size(390, 1400),
        );
        // Allow async PackageInfo.fromPlatform() fallback to complete.
        await tester.pump(const Duration(milliseconds: 50));

        expect(tester.takeException(), isNull);
        expect(find.text(SettingsStrings.versionLabel), findsOneWidget);
        expect(find.text(yappVersion), findsOneWidget);
        expect(find.text('Privacy Policy'), findsOneWidget);
        expect(find.text('Terms of Use'), findsOneWidget);
        expect(find.text('Child Safety Standards'), findsOneWidget);
        expect(find.text('Support & Contact'), findsOneWidget);
        expect(find.text('Open Source Licenses'), findsOneWidget);
      },
    );
  });
}
