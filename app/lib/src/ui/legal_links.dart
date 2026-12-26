// Legal and support pages hosted on the same origin as the configured Yappitron server.

import 'package:material_ui/material_ui.dart';

import 'media/links.dart';

/// Developer & support contact information shown in legal/moderation flows.
const yappDeveloperName = 'Alexander Dial';
const yappSupportEmail = 'alex.dial@outlook.com';

/// Builds a same-origin URI for one of the server's hosted legal/support pages
/// (`/privacy`, `/terms`, `/support`, `/delete-account`, `/child-safety`).
Uri? legalPageUri(String serverUrl, String path) {
  final origin = Uri.tryParse(serverUrl);
  if (origin == null || !(origin.isScheme('http') || origin.isScheme('https')) || origin.host.isEmpty) {
    return null;
  }
  return Uri(
    scheme: origin.scheme,
    host: origin.host,
    port: origin.hasPort ? origin.port : null,
    path: path.startsWith('/') ? path : '/$path',
  );
}

/// Opens a same-origin legal or support page in the external browser without the untrusted-link prompt.
Future<void> openLegalPage(BuildContext context, String serverUrl, String path) async {
  final uri = legalPageUri(serverUrl, path);
  if (uri == null) return;
  await openLink(context, uri, confirm: false);
}
