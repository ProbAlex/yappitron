// Shared helpers for the screen tests: pump a widget at a given window size with the system text
// scale applied the way the platform applies it (through MediaQuery, under the app's own theme).
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yappitron/src/ui/theme/theme.dart';

/// The window sizes the screens must work at (phone, small phone, tablet, desktop).
const phoneSmall = Size(360, 740);
const phone = Size(390, 844);
const tablet = Size(768, 1024);
const desktop = Size(1280, 800);

/// Text scale the screens must survive without overflow (the spec asks for 1.3).
const double largeText = 1.3;

Future<void> pumpAt(
  WidgetTester tester,
  Size size,
  Widget home, {
  Brightness brightness = Brightness.light,
  ThemeMode mode = ThemeMode.light,
  double textScale = largeText,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: yapTheme(Brightness.light),
      darkTheme: yapTheme(Brightness.dark),
      themeMode: mode,
      debugShowCheckedModeBanner: false,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(size: size, textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: home,
    ),
  );
  // Not pumpAndSettle: a busy spinner never settles.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}
