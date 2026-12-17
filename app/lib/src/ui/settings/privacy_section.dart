// Privacy: who may reach me, typing and receipts, link previews and blocked people.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/settings.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import 'settings_widgets.dart';

class PrivacySection extends StatefulWidget {
  const PrivacySection({super.key, required this.app});
  final YapApp app;

  @override
  State<PrivacySection> createState() => _PrivacySectionState();
}

class _PrivacySectionState extends State<PrivacySection> {
  Audience? _requests;
  Audience? _groups;
  bool _loading = true;
  bool _failed = false;

  YapApp get app => widget.app;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final p = await app.loadPrivacy();
      await app.refreshBlocks();
      if (!mounted) return;
      setState(() {
        _requests = p.requests;
        _groups = p.groups;
        _loading = false;
      });
    } on ApiException {
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  Future<void> _setAudience({Audience? requests, Audience? groups}) async {
    final r = requests ?? _requests!;
    final g = groups ?? _groups!;
    final beforeRequests = _requests;
    final beforeGroups = _groups;
    setState(() {
      _requests = r;
      _groups = g;
    });
    try {
      await app.setPrivacy(r, g);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _requests = beforeRequests;
        _groups = beforeGroups;
      });
      settingsSnack(context, e.message);
    }
  }

  Future<void> _setPreviews(bool on) async {
    if (!on) {
      await app.setLinkPreviews(false);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text(SettingsStrings.previewsDialogTitle),
        content: const Text(SettingsStrings.previewsDialogBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text(SettingsStrings.previewsKeepOff)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text(SettingsStrings.previewsTurnOn)),
        ],
      ),
    );
    if (ok == true) await app.setLinkPreviews(true);
  }

  Future<void> _block() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text(SettingsStrings.blockPromptTitle),
        content: TextField(
          controller: controller,
          autofocus: true,
          autocorrect: false,
          decoration: const InputDecoration(labelText: SettingsStrings.blockPromptLabel),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text(SettingsStrings.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text(SettingsStrings.blockAdd)),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      await app.block(name);
    } on ApiException catch (e) {
      if (mounted) settingsSnack(context, e.message);
    }
  }

  Future<void> _unblock(String name) async {
    try {
      await app.unblock(name);
    } on ApiException catch (e) {
      if (mounted) settingsSnack(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(YapSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(SettingsStrings.loadFailed, textAlign: TextAlign.center),
              const SizedBox(height: YapSpace.lg),
              OutlinedButton(onPressed: _load, child: const Text(SettingsStrings.retry)),
            ],
          ),
        ),
      );
    }
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final s = app.settings;
        final ready = !_loading && _requests != null && _groups != null;
        return SettingsList(children: [
          const YapSectionHeader(title: SettingsStrings.requestsTitle),
          ChoiceTile<Audience>(
            title: SettingsStrings.requestsTitle,
            subtitle: SettingsStrings.requestsHelp,
            value: _requests ?? Audience.everyone,
            enabled: ready,
            options: const [
              ChoiceOption(Audience.everyone, SettingsStrings.requestsEveryone, SettingsStrings.requestsEveryoneHelp),
              ChoiceOption(Audience.nobody, SettingsStrings.requestsNobody, SettingsStrings.requestsNobodyHelp),
            ],
            onChanged: (v) => _setAudience(requests: v),
          ),
          ChoiceTile<Audience>(
            title: SettingsStrings.groupsTitle,
            subtitle: SettingsStrings.groupsHelp,
            value: _groups ?? Audience.everyone,
            enabled: ready,
            options: const [
              ChoiceOption(Audience.everyone, SettingsStrings.requestsEveryone, SettingsStrings.requestsEveryoneHelp),
              ChoiceOption(Audience.nobody, SettingsStrings.requestsNobody, SettingsStrings.requestsNobodyHelp),
            ],
            onChanged: (v) => _setAudience(groups: v),
          ),
          const YapSectionHeader(title: SettingsStrings.typingTitle),
          ChoiceTile<TypingMode>(
            title: SettingsStrings.typingTitle,
            subtitle: SettingsStrings.typingHelp,
            value: s.typingMode,
            options: const [
              ChoiceOption(TypingMode.preview, SettingsStrings.typingPreview, SettingsStrings.typingPreviewHelp),
              ChoiceOption(TypingMode.indicator, SettingsStrings.typingIndicator, SettingsStrings.typingIndicatorHelp),
              ChoiceOption(TypingMode.off, SettingsStrings.typingOff, SettingsStrings.typingOffHelp),
            ],
            onChanged: (v) => app.updateSettings((x) => x.typingMode = v),
          ),
          YapSwitchTile(
            title: SettingsStrings.deliveredTitle,
            subtitle: SettingsStrings.deliveredHelp,
            value: s.sendDelivered,
            onChanged: (v) => app.updateSettings((x) => x.sendDelivered = v),
          ),
          YapSwitchTile(
            title: SettingsStrings.readTitle,
            subtitle: SettingsStrings.readHelp,
            value: s.sendRead,
            onChanged: (v) => app.updateSettings((x) => x.sendRead = v),
          ),
          const YapSectionHeader(title: SettingsStrings.previewsTitle),
          YapSwitchTile(
            title: SettingsStrings.previewsTitle,
            subtitle: SettingsStrings.previewsHelp,
            value: s.linkPreviews,
            onChanged: _setPreviews,
          ),
          const YapSectionHeader(title: SettingsStrings.blockedTitle),
          Padding(
            padding: const EdgeInsets.fromLTRB(YapSpace.lg, 0, YapSpace.lg, YapSpace.sm),
            child: Text(SettingsStrings.blockedHelp, style: Theme.of(context).textTheme.bodySmall),
          ),
          if (app.blockedUsers.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: YapSpace.lg, vertical: YapSpace.sm),
              child: Text(SettingsStrings.blockedNone, style: TextStyle(color: context.yap.textMuted)),
            ),
          for (final name in app.blockedUsers)
            ListTile(
              title: Text(name),
              trailing: TextButton(
                onPressed: () => _unblock(name),
                child: Text('${SettingsStrings.unblock} $name', overflow: TextOverflow.ellipsis),
              ),
            ),
          YapSettingsTile(
            title: SettingsStrings.blockAdd,
            icon: Icons.block,
            onTap: _block,
          ),
        ]);
      },
    );
  }
}
