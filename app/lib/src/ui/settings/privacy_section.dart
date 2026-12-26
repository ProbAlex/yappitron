// Privacy: who may reach me, typing and receipts, link previews and blocked people.

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/settings.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import 'settings_group.dart';
import 'settings_widgets.dart';

class PrivacySection extends StatefulWidget {
  const PrivacySection({super.key, required this.app, this.largeTitle});
  final YapApp app;
  final String? largeTitle;

  @override
  State<PrivacySection> createState() => _PrivacySectionState();
}

class _PrivacySectionState extends State<PrivacySection> {
  Audience? _requests;
  Audience? _groups;
  bool _loading = true;
  bool _failed = false;
  late Listenable _listenable = _merge(widget.app);

  static Listenable _merge(YapApp app) =>
      Listenable.merge([app.rootChanges, app.chatListChanges]);

  YapApp get app => widget.app;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PrivacySection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) _listenable = _merge(widget.app);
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
    } catch (_) {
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
      return SettingsList(
        largeTitle: widget.largeTitle,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: YapSpace.xl, vertical: YapSpace.xxl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(SettingsStrings.loadFailed, textAlign: TextAlign.center),
                const SizedBox(height: YapSpace.lg),
                OutlinedButton(onPressed: _load, child: const Text(SettingsStrings.retry)),
              ],
            ),
          ),
        ],
      );
    }
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final s = app.settings;
        final ready = !_loading && _requests != null && _groups != null;
        return SettingsList(largeTitle: widget.largeTitle, children: [
          SettingsGroup(
            children: [
              ChoiceTile<Audience>(
                title: SettingsStrings.requestsTitle,
                subtitle: SettingsStrings.requestsHelp,
                icon: Icons.person_add_alt_outlined,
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
                icon: Icons.groups_outlined,
                value: _groups ?? Audience.everyone,
                enabled: ready,
                options: const [
                  ChoiceOption(Audience.everyone, SettingsStrings.requestsEveryone, SettingsStrings.requestsEveryoneHelp),
                  ChoiceOption(Audience.nobody, SettingsStrings.requestsNobody, SettingsStrings.requestsNobodyHelp),
                ],
                onChanged: (v) => _setAudience(groups: v),
              ),
            ],
          ),
          SettingsGroup(
            children: [
              ChoiceTile<TypingMode>(
                title: SettingsStrings.typingTitle,
                subtitle: SettingsStrings.typingHelp,
                icon: Icons.keyboard_outlined,
                value: s.typingMode,
                options: const [
                  ChoiceOption(TypingMode.preview, SettingsStrings.typingPreview, SettingsStrings.typingPreviewHelp),
                  ChoiceOption(TypingMode.indicator, SettingsStrings.typingIndicator, SettingsStrings.typingIndicatorHelp),
                  ChoiceOption(TypingMode.off, SettingsStrings.typingOff, SettingsStrings.typingOffHelp),
                ],
                onChanged: (v) => app.updateSettings((x) => x.typingMode = v),
              ),
              SettingsSwitchRow(
                title: SettingsStrings.deliveredTitle,
                subtitle: SettingsStrings.deliveredHelp,
                icon: Icons.done_all,
                value: s.sendDelivered,
                onChanged: (v) => app.updateSettings((x) => x.sendDelivered = v),
              ),
              SettingsSwitchRow(
                title: SettingsStrings.readTitle,
                subtitle: SettingsStrings.readHelp,
                icon: Icons.visibility_outlined,
                value: s.sendRead,
                onChanged: (v) => app.updateSettings((x) => x.sendRead = v),
              ),
            ],
          ),
          SettingsGroup(
            children: [
              SettingsSwitchRow(
                title: SettingsStrings.previewsTitle,
                subtitle: SettingsStrings.previewsHelp,
                icon: Icons.link,
                value: s.linkPreviews,
                onChanged: _setPreviews,
              ),
            ],
          ),
          SettingsGroup(
            header: SettingsStrings.blockedTitle,
            footer: SettingsStrings.blockedHelp,
            children: [
              if (app.blockedUsers.isEmpty)
                SettingsRow(title: SettingsStrings.blockedNone),
              for (final name in app.blockedUsers)
                SettingsRow(
                  title: name,
                  icon: Icons.person_outline,
                  tone: SettingsTone.muted,
                  trailing: TextButton(
                    onPressed: () => _unblock(name),
                    child: Text('${SettingsStrings.unblock} $name', overflow: TextOverflow.ellipsis),
                  ),
                ),
              SettingsRow(
                title: SettingsStrings.blockAdd,
                icon: Icons.block,
                onTap: _block,
              ),
            ],
          ),
        ]);
      },
    );
  }
}
