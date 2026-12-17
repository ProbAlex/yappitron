// The sign-in, sign-up and reset screens at phone and desktop sizes, with large text.
// Run with: flutter test test/ui_auth_test.dart  (no native library needed)
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/ui/auth_layout.dart';
import 'package:yappitron/src/ui/auth_screen.dart';
import 'package:yappitron/src/ui/strings/auth.dart';
import 'package:yappitron/src/ui/theme/ghost_bubble.dart';

import 'ui_test_harness.dart';

void main() {
  late AuthFields fields;

  setUp(() => fields = AuthFields());
  tearDown(() => fields.dispose());

  AuthView view(
    AuthStep step, {
    bool busy = false,
    String? error,
    AuthField? errorField,
    String? notice,
  }) => AuthView(
    step: step,
    fields: fields,
    busy: busy,
    serverUrl: 'https://chat.example.com',
    error: error,
    errorField: errorField,
    notice: notice,
    onStep: (_) {},
    onLogin: () {},
    onSendCode: (_) {},
    onVerify: (_) {},
    onSignup: () {},
    onReset: () {},
    onChangeServer: () {},
  );

  const sizes = {
    'phone 360x740': phoneSmall,
    'phone 390x844': phone,
    'tablet 768x1024': tablet,
    'desktop 1280x800': desktop,
  };

  for (final entry in sizes.entries) {
    group('at ${entry.key}', () {
      testWidgets('log in: fields and buttons are there, nothing overflows', (
        tester,
      ) async {
        await pumpAt(tester, entry.value, view(AuthStep.login));
        expect(tester.takeException(), isNull);
        expect(
          find.widgetWithText(FilledButton, AuthStrings.logIn),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(TextButton, AuthStrings.forgotPassword),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(TextButton, AuthStrings.createAccount),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel(AuthStrings.username), findsWidgets);
        expect(find.text('Yappitron'), findsOneWidget);
      });

      testWidgets('sign up with an email code: email field and send button', (
        tester,
      ) async {
        await pumpAt(tester, entry.value, view(AuthStep.signupEmail));
        expect(tester.takeException(), isNull);
        expect(
          find.widgetWithText(FilledButton, AuthStrings.sendCode),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel(AuthStrings.emailAddress), findsWidgets);
        expect(find.text(AuthStrings.emailHelp), findsOneWidget);
      });

      testWidgets('code step, account step and reset step lay out', (
        tester,
      ) async {
        for (final step in [
          AuthStep.signupCode,
          AuthStep.signupAccount,
          AuthStep.resetPassword,
        ]) {
          await pumpAt(tester, entry.value, view(step));
          expect(tester.takeException(), isNull, reason: 'step $step');
        }
        await pumpAt(tester, entry.value, view(AuthStep.signupAccount));
        expect(
          find.widgetWithText(FilledButton, AuthStrings.createAccountButton),
          findsOneWidget,
        );
        expect(find.byType(PasswordLengthHint), findsOneWidget);
      });

      testWidgets('a notice and a server error both fit', (tester) async {
        await pumpAt(
          tester,
          entry.value,
          view(
            AuthStep.login,
            notice: AuthStrings.passwordChanged,
            error: AuthStrings.wrongLogin,
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.text(AuthStrings.wrongLogin), findsOneWidget);
        expect(find.text(AuthStrings.passwordChanged), findsOneWidget);
      });
    });
  }

  testWidgets('a busy button keeps its label and shows a spinner', (
    tester,
  ) async {
    await pumpAt(tester, phone, view(AuthStep.login, busy: true));
    expect(find.text(AuthStrings.logIn), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, AuthStrings.logIn),
    );
    expect(
      button.onPressed,
      isNull,
      reason: 'a busy button cannot be pressed again',
    );
  });

  testWidgets('a field error sits under its field, not in the banner', (
    tester,
  ) async {
    await pumpAt(
      tester,
      phone,
      view(
        AuthStep.signupAccount,
        error: AuthStrings.passwordsDoNotMatch,
        errorField: AuthField.repeat,
      ),
    );
    expect(
      find.descendant(
        of: find.byType(InputDecorator),
        matching: find.text(AuthStrings.passwordsDoNotMatch),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a server error is shown above the buttons, once', (
    tester,
  ) async {
    await pumpAt(
      tester,
      phone,
      view(AuthStep.login, error: AuthStrings.wrongLogin),
    );
    expect(find.text(AuthStrings.wrongLogin), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(InputDecorator),
        matching: find.text(AuthStrings.wrongLogin),
      ),
      findsNothing,
    );
  });

  testWidgets(
    'password visibility is an icon button with a label, and toggles',
    (tester) async {
      await pumpAt(tester, phone, view(AuthStep.login));
      final toggle = find.byTooltip(AuthStrings.showPassword);
      expect(toggle, findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byTooltip(AuthStrings.hidePassword), findsOneWidget);
    },
  );

  testWidgets('password length hint counts down to the minimum', (
    tester,
  ) async {
    fields.password.text = 'short';
    await pumpAt(tester, phone, view(AuthStep.signupAccount));
    expect(find.text(AuthStrings.passwordCharactersLeft(5)), findsOneWidget);
    fields.password.text = 'long enough password';
    await tester.pump();
    expect(find.text(AuthStrings.passwordLongEnough), findsOneWidget);
  });

  testWidgets('every tappable control is at least 48dp', (tester) async {
    await pumpAt(tester, phone, view(AuthStep.login), textScale: 1);
    for (final finder in [
      find.widgetWithText(FilledButton, AuthStrings.logIn),
      find.widgetWithText(TextButton, AuthStrings.forgotPassword),
      find.byTooltip(AuthStrings.showPassword),
    ]) {
      final size = tester.getSize(finder);
      expect(size.height, greaterThanOrEqualTo(48), reason: '$finder');
    }
  });

  testWidgets('an input shows the autofill hints the platform needs', (
    tester,
  ) async {
    await pumpAt(tester, phone, view(AuthStep.login));
    final username = tester.widget<TextField>(find.byType(TextField).first);
    expect(username.autofillHints, contains(AutofillHints.username));
    final password = tester.widget<TextField>(find.byType(TextField).last);
    expect(password.autofillHints, contains(AutofillHints.password));
  });

  testWidgets(
    'phones use the full width; desktop uses a card of at most 420dp',
    (tester) async {
      await pumpAt(tester, phoneSmall, view(AuthStep.login), textScale: 1);
      final phoneField = tester.getSize(find.byType(TextField).first);
      expect(phoneField.width, closeTo(phoneSmall.width - 2 * 16, 1));

      await pumpAt(tester, desktop, view(AuthStep.login), textScale: 1);
      final desktopField = tester.getSize(find.byType(TextField).first);
      expect(desktopField.width, lessThanOrEqualTo(authCardMaxWidth));
      expect(desktopField.width, greaterThan(300));
    },
  );

  testWidgets('the welcome demo is still with reduce motion, and is not read out', (tester) async {
    await pumpAt(
      tester,
      phone,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: view(AuthStep.login),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text(AuthStrings.demoLine), findsOneWidget);
    expect(find.byType(GhostBubble), findsNothing, reason: 'no typing, no caret, no glow');
    expect(find.bySemanticsLabel(AuthStrings.demoLine), findsNothing);
  });

  testWidgets('the welcome demo types once, then settles and nothing loops', (tester) async {
    await pumpAt(tester, phone, view(AuthStep.login));
    expect(find.byType(GhostBubble), findsOneWidget, reason: 'still typing');
    // The demo is finite: once the line is in, the still bubble replaces it and the tree settles.
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
    expect(tester.takeException(), isNull);
    expect(find.byType(GhostBubble), findsNothing);
    expect(find.text(AuthStrings.demoLine), findsOneWidget);
  });

  testWidgets('the primary button stays in view on a short phone with a long form', (tester) async {
    await pumpAt(tester, phoneSmall, view(AuthStep.signupAccount));
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.widgetWithText(FilledButton, AuthStrings.createAccountButton));
    expect(find.widgetWithText(FilledButton, AuthStrings.createAccountButton), findsOneWidget);
  });
}
