// The waiting, restoring and recovery-key screens. Run with: flutter test test/ui_link_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/ui/link_screen.dart';
import 'package:yappitron/src/ui/strings/link.dart';

import 'ui_test_harness.dart';

const _code = 'A1B2-C3D4-E5F6-0718-29AB';

void main() {
  for (final entry in const {
    'phone 360x740': phoneSmall,
    'desktop 1280x800': desktop,
  }.entries) {
    group('at ${entry.key}', () {
      testWidgets(
        'waiting for approval shows the code and the approve button',
        (tester) async {
          await pumpAt(
            tester,
            entry.value,
            LinkView(
              restoring: false,
              fingerprint: _code,
              onRecovery: () {},
              onLogout: () {},
            ),
          );
          expect(tester.takeException(), isNull);
          expect(find.text(LinkStrings.approveThisDevice), findsOneWidget);
          expect(find.text(LinkStrings.lostOtherDevices), findsOneWidget);
          expect(find.text(LinkStrings.logOut), findsOneWidget);
          expect(
            find.bySemanticsLabel('${LinkStrings.deviceCodeLabel} $_code'),
            findsOneWidget,
          );
        },
      );

      testWidgets('restoring the history key shows the recovery key button', (
        tester,
      ) async {
        await pumpAt(
          tester,
          entry.value,
          LinkView(restoring: true, onRecovery: () {}, onLogout: () {}),
        );
        expect(tester.takeException(), isNull);
        expect(find.text(LinkStrings.restoreHistoryKey), findsOneWidget);
        expect(find.text(LinkStrings.enterRecoveryKey), findsOneWidget);
      });

      testWidgets(
        'the recovery key dialog keeps Continue disabled until the box is ticked',
        (tester) async {
          await pumpAt(
            tester,
            entry.value,
            Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const RecoveryKeyDialog(
                      recoveryKey: 'ABCD-EFGH-IJKL',
                      onContinue: _noop,
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          );
          await tester.tap(find.text('open'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(tester.takeException(), isNull);
          expect(find.text(LinkStrings.saveRecoveryKey), findsOneWidget);
          expect(find.text('ABCD-EFGH-IJKL'), findsOneWidget);
          final cont = tester.widget<FilledButton>(
            find.widgetWithText(FilledButton, LinkStrings.continueButton),
          );
          expect(cont.onPressed, isNull);
          await tester.ensureVisible(find.text(LinkStrings.savedRecoveryKey));
          await tester.tap(find.text(LinkStrings.savedRecoveryKey));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          final enabled = tester.widget<FilledButton>(
            find.widgetWithText(FilledButton, LinkStrings.continueButton),
          );
          expect(enabled.onPressed, isNotNull);
          expect(tester.takeException(), isNull);
        },
      );
    });
  }

  testWidgets(
    'the fingerprint wraps by group instead of overflowing at large text',
    (tester) async {
      await pumpAt(
        tester,
        phoneSmall,
        const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: FingerprintCode(code: _code),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      // Five groups, each a Text.
      for (final g in _code.split('-')) {
        expect(find.text(g), findsOneWidget);
      }
    },
  );

  testWidgets('an unknown fingerprint shows a placeholder', (tester) async {
    await pumpAt(
      tester,
      phone,
      const Scaffold(body: FingerprintCode(code: null)),
    );
    expect(find.text('...'), findsOneWidget);
  });
}

void _noop() {}
