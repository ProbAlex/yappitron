// Account: the username and server, and deleting the account (with a typed confirmation).

import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import 'avatar_picker_sheet.dart';
import 'settings_group.dart';
import 'profile_link.dart';
import 'settings_widgets.dart';

class AccountSection extends StatefulWidget {
  const AccountSection({super.key, required this.app, this.largeTitle});
  final YapApp app;
  final String? largeTitle;

  @override
  State<AccountSection> createState() => _AccountSectionState();
}

class _AccountSectionState extends State<AccountSection> {
  late Listenable _listenable = _merge(widget.app);

  static Listenable _merge(YapApp app) =>
      Listenable.merge([app.rootChanges, app.chatListChanges, app.avatarChanges]);

  @override
  void didUpdateWidget(AccountSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) _listenable = _merge(widget.app);
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        return SettingsList(largeTitle: widget.largeTitle, children: [
          SettingsGroup(
            children: [
              SettingsRow(
                key: const ValueKey('settings-profile-picture'),
                title: SettingsStrings.profilePictureTitle,
                subtitle: SettingsStrings.profilePictureHelp,
                icon: Icons.account_circle_outlined,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ExcludeSemantics(
                      child: YapAvatar(
                        name: app.username ?? '',
                        size: 32,
                      ),
                    ),
                    const SizedBox(width: YapSpace.xs),
                    Icon(
                      Icons.chevron_right,
                      size: 22,
                      color: context.yap.textMuted,
                    ),
                  ],
                ),
                onTap: () => showAvatarPickerSheet(context, app),
              ),
              SettingsRow(
                title: SettingsStrings.usernameLabel,
                subtitle: '${app.username ?? ''}\n${SettingsStrings.usernameHelp}',
                icon: Icons.alternate_email,
              ),
              if (app.username != null)
                SettingsRow(title: SettingsStrings.myLink, icon: Icons.qr_code, onTap: () => showProfileLink(context, app)),
              SettingsRow(
                title: SettingsStrings.serverLabel,
                subtitle: app.serverUrl,
                icon: Icons.dns_outlined,
              ),
            ],
          ),
          SettingsGroup(
            destructive: true,
            footer: SettingsStrings.deleteAccountHelp,
            children: [
              SettingsRow(
                title: SettingsStrings.deleteAccountTitle,
                icon: Icons.person_remove_outlined,
                destructive: true,
                onTap: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (sheet) => _DeleteAccountSheet(app: app, rootContext: context),
                ),
              ),
            ],
          ),
        ]);
      },
    );
  }
}

/// What is removed, and a typed username before the delete button works.
class _DeleteAccountSheet extends StatefulWidget {
  const _DeleteAccountSheet({required this.app, required this.rootContext});
  final YapApp app;

  /// The context of the settings page: after a successful delete it goes back to the start.
  final BuildContext rootContext;

  @override
  State<_DeleteAccountSheet> createState() => _DeleteAccountSheetState();
}

class _DeleteAccountSheetState extends State<_DeleteAccountSheet> {
  final _typed = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _typed.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  bool get _matches => _typed.text.trim().toLowerCase() == (widget.app.username ?? '\u0000');

  Future<void> _delete() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.app.deleteAccount(_typed.text);
      if (!mounted) return;
      Navigator.of(context).pop();
      if (widget.rootContext.mounted) Navigator.of(widget.rootContext).popUntil((r) => r.isFirst);
    } on ApiException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.message.trim().isEmpty
              ? 'Something went wrong. Check your connection and try again.'
              : e.message,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Something went wrong. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.lg, YapSpace.lg, bottom + YapSpace.lg),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(SettingsStrings.deleteSheetTitle, style: theme.textTheme.titleLarge),
              const SizedBox(height: YapSpace.md),
              const Text(SettingsStrings.deleteWhat),
              const SizedBox(height: YapSpace.sm),
              const Text(SettingsStrings.deleteWhatChats),
              const SizedBox(height: YapSpace.sm),
              const Text(SettingsStrings.deleteWhatOthers),
              const SizedBox(height: YapSpace.sm),
              const Text(SettingsStrings.deleteWhatHere),
              const SizedBox(height: YapSpace.sm),
              Text(SettingsStrings.deleteWhatNever, style: TextStyle(color: context.yap.danger, fontWeight: FontWeight.w600)),
              const SizedBox(height: YapSpace.lg),
              TextField(
                controller: _typed,
                autocorrect: false,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: SettingsStrings.deleteTypeLabel,
                  hintText: widget.app.username,
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: YapSpace.sm),
                Text(_error!, style: TextStyle(color: context.yap.danger)),
              ],
              const SizedBox(height: YapSpace.lg),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: context.yap.danger, foregroundColor: context.yap.onDanger),
                onPressed: _matches && !_busy ? _delete : null,
                child: const Text(SettingsStrings.deleteConfirm),
              ),
              const SizedBox(height: YapSpace.sm),
              TextButton(
                onPressed: _busy ? null : () => Navigator.pop(context),
                child: const Text(SettingsStrings.cancel),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
