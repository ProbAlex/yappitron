import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../state/app_state.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/yap_sheet.dart';

/// The link includes exactly one canonical username, and uses the account's own server.
Uri profileLink(String server, String username) {
  final origin = Uri.parse(server);
  return Uri(scheme: origin.scheme, host: origin.host, port: origin.hasPort ? origin.port : null, path: '/@$username');
}

String? inviteUsername(Uri url) {
  final segments = url.pathSegments;
  if (segments.length != 1 || !segments.single.startsWith('@')) return null;
  final name = segments.single.substring(1);
  return RegExp(r'^[a-zA-Z0-9_]{3,24}$').hasMatch(name) ? name.toLowerCase() : null;
}

Future<void> showProfileLink(BuildContext context, YapApp app) {
  final name = app.username;
  if (name == null) return Future.value();
  final uri = profileLink(app.serverUrl, name);
  final link = uri.toString();
  return YapSheet.show<void>(context, builder: (context) => Padding(
    padding: const EdgeInsets.all(YapSpace.lg),
    child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text(SettingsStrings.myLink, style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: YapSpace.md),
      Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 216), child: AspectRatio(aspectRatio: 1, child: QrImageView(data: link, backgroundColor: Colors.white, semanticsLabel: SettingsStrings.myLinkQr)))),
      const SizedBox(height: YapSpace.md),
      SelectableText(link, textAlign: TextAlign.center),
      const SizedBox(height: YapSpace.md),
      Wrap(spacing: YapSpace.sm, runSpacing: YapSpace.sm, alignment: WrapAlignment.center, children: [
        OutlinedButton.icon(icon: const Icon(Icons.copy), label: const Text(SettingsStrings.copyLink), onPressed: () async {
          await Clipboard.setData(ClipboardData(text: link));
          if (context.mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text(SettingsStrings.linkCopied)));
        }),
        Builder(builder: (buttonContext) => FilledButton.icon(icon: const Icon(Icons.share_outlined), label: const Text(SettingsStrings.shareLink), onPressed: () async {
          final box = buttonContext.findRenderObject() as RenderBox;
          try {
            await SharePlus.instance.share(ShareParams(text: link, sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size));
          } catch (_) {
            await Clipboard.setData(ClipboardData(text: link));
            if (buttonContext.mounted) ScaffoldMessenger.maybeOf(buttonContext)?.showSnackBar(const SnackBar(content: Text(SettingsStrings.linkCopied)));
          }
        })),
      ]),
      const SizedBox(height: YapSpace.sm),
      Text(SettingsStrings.myLinkHelp, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.yap.textMuted)),
    ])),
  ));
}
