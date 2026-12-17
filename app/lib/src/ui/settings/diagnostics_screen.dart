// Diagnostics: the last events of photos, videos and sending, with Copy (for a bug report) and Clear.
// The events hold no message text, names or keys (see state/diagnostics.dart).

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/diagnostics.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import 'settings_group.dart';

class DiagnosticsScreen extends StatelessWidget {
  const DiagnosticsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(SettingsStrings.diagnosticsTitle),
        actions: [
          TextButton(
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              await Clipboard.setData(ClipboardData(text: diagnostics.asText()));
              messenger.showSnackBar(const SnackBar(content: Text(SettingsStrings.diagnosticsCopied)));
            },
            child: const Text(SettingsStrings.diagnosticsCopy),
          ),
          TextButton(onPressed: diagnostics.clear, child: const Text(SettingsStrings.diagnosticsClear)),
        ],
      ),
      body: ListenableBuilder(
        listenable: diagnostics,
        builder: (context, _) {
          final events = diagnostics.events;
          return ListView(
            padding: const EdgeInsets.only(bottom: YapSpace.xxxl),
            children: [
              SettingsGroup(
                footer: SettingsStrings.diagnosticsIntro,
                children: events.isEmpty
                    ? [SettingsRow(title: SettingsStrings.diagnosticsEmpty, tone: SettingsTone.muted)]
                    : [
                        for (final e in events)
                          SettingsRow(
                            title: e.message,
                            subtitle: '${_clock(e.time)}  ${e.area}  ${e.code}',
                            tone: SettingsTone.muted,
                          ),
                      ],
              ),
            ],
          );
        },
      ),
    );
  }
}

String _clock(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}
