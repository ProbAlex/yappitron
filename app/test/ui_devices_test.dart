// The device list, pending approvals and the remove sheet. Run with: flutter test test/ui_devices_test.dart
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/api/api_client.dart';
import 'package:yappitron/src/state/app_state.dart';
import 'package:yappitron/src/ui/devices_screen.dart';
import 'package:yappitron/src/ui/settings/settings_group.dart';
import 'package:yappitron/src/ui/strings/devices.dart';

import 'ui_test_harness.dart';

final _devices = [
  DeviceDto(id: '1', name: 'Laptop', status: 'approved', current: true),
  DeviceDto(id: '2', name: 'Phone', status: 'approved', current: false),
  DeviceDto(id: '3', name: 'Tablet', status: 'pending', current: false),
];

void main() {
  for (final entry in const {
    'phone 360x740': phoneSmall,
    'desktop 1280x800': desktop,
  }.entries) {
    testWidgets('device list at ${entry.key}, large text, no overflow', (
      tester,
    ) async {
      await pumpAt(
        tester,
        entry.value,
        Scaffold(
          body: DevicesView(
            devices: _devices,
            pending: [
              PendingLink(id: 'p', name: 'Work laptop', linkPub: Uint8List(0)),
            ],
            onReview: (_) {},
            onRemove: (_) {},
            onNewRecoveryKey: () {},
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(
        find.text(DevicesStrings.wantsToJoin('Work laptop')),
        findsOneWidget,
      );
      expect(find.text(DevicesStrings.review), findsOneWidget);
      expect(find.text('Laptop'), findsOneWidget);
      // The list is lazy: scroll to the row at the bottom before asserting on it.
      await tester.scrollUntilVisible(
        find.text(DevicesStrings.newRecoveryKey),
        200,
        scrollable: find.byType(Scrollable),
      );
      expect(find.text(DevicesStrings.newRecoveryKey), findsOneWidget);
      expect(
        find.byTooltip(DevicesStrings.removeDevice('Phone')),
        findsOneWidget,
      );
    });
  }

  testWidgets(
    'the last approved device, when it is this one, has no remove button',
    (tester) async {
      await pumpAt(
        tester,
        phone,
        Scaffold(
          body: DevicesView(
            devices: [
              DeviceDto(
                id: '1',
                name: 'Laptop',
                status: 'approved',
                current: true,
              ),
            ],
            pending: const [],
            onReview: (_) {},
            onRemove: (_) {},
            onNewRecoveryKey: () {},
          ),
        ),
      );
      expect(find.byTooltip(DevicesStrings.removeThisDevice), findsNothing);
    },
  );

  testWidgets(
    'the remove sheet asks, with a visible cancel and a remove button',
    (tester) async {
      bool? answer;
      await pumpAt(
        tester,
        phone,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                answer = await showModalBottomSheet<bool>(
                  context: context,
                  builder: (_) => RemoveDeviceSheet(device: _devices[1]),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(
        find.text(DevicesStrings.removeDeviceQuestion('Phone')),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(TextButton, DevicesStrings.cancel),
        findsOneWidget,
      );
      await tester.tap(
        find.widgetWithText(FilledButton, DevicesStrings.remove),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(answer, isTrue);
    },
  );

  testWidgets('the current device has a badge, and devices get an icon from their name', (tester) async {
    await pumpAt(
      tester,
      phone,
      Scaffold(
        body: DevicesView(
          devices: _devices,
          pending: const [],
          onReview: (_) {},
          onRemove: (_) {},
          onNewRecoveryKey: () {},
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text(DevicesStrings.thisDevice), findsOneWidget);
    expect(deviceIconFor('Laptop'), Icons.laptop_mac_outlined);
    expect(deviceIconFor('Pixel phone'), Icons.smartphone_outlined);
    expect(deviceIconFor('iPad'), Icons.tablet_mac_outlined);
    expect(deviceIconFor('Office PC'), Icons.desktop_windows_outlined);
    expect(deviceIconFor('Firefox'), Icons.language);
    expect(deviceIconFor('Something else'), Icons.devices_outlined);
    expect(find.byType(SettingsGroup), findsWidgets);
  });
}
