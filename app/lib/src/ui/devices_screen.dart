import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import 'link_screen.dart';
import 'settings/settings_group.dart';
import 'strings/devices.dart';
import 'theme/theme.dart';
import 'theme/widgets.dart';

/// The account's devices: approve new ones, remove old ones, replace the recovery key.
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key, required this.app});
  final YapApp app;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  late Future<List<DeviceDto>> _devices = widget.app.listDevices();
  late Listenable _listenable = _merge(widget.app);

  static Listenable _merge(YapApp app) =>
      Listenable.merge([app.rootChanges, app.chatListChanges]);

  YapApp get app => widget.app;

  @override
  void didUpdateWidget(DevicesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) {
      _listenable = _merge(widget.app);
      _devices = widget.app.listDevices();
    }
  }

  void _reload() => setState(() => _devices = app.listDevices());

  void _snack(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(DevicesStrings.title)),
      body: ListenableBuilder(
        listenable: _listenable,
        builder: (context, _) => FutureBuilder<List<DeviceDto>>(
          future: _devices,
          builder: (context, snap) {
            if (snap.hasError) {
              final e = snap.error;
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(YapSpace.xl),
                  child: Text(
                    e is ApiException && e.message.trim().isNotEmpty
                        ? e.message
                        : 'Something went wrong. Check your connection and try again.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: context.yap.danger),
                  ),
                ),
              );
            }
            final list = snap.data;
            if (list == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return DevicesView(
              devices: list,
              pending: app.pendingLinks,
              onReview: (link) async {
                await showApprovalDialog(context, app, link);
                _reload();
              },
              onRemove: _confirmRemove,
              onNewRecoveryKey: _newRecoveryKey,
            );
          },
        ),
      ),
    );
  }

  Future<void> _confirmRemove(DeviceDto d) async {
    final ok = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      builder: (context) => RemoveDeviceSheet(device: d),
    );
    if (ok != true) return;
    try {
      await app.removeDevice(d.id);
      if (!d.current && mounted) _reload();
    } on ApiException catch (e) {
      if (mounted) _snack(e.message);
    }
  }

  Future<void> _newRecoveryKey() async {
    try {
      await app.createNewRecoveryKey();
      if (mounted && app.recoveryKeyToShow != null) {
        await showRecoveryKeyDialog(context, app, app.recoveryKeyToShow!);
      }
    } on ApiException catch (e) {
      if (mounted) _snack(e.message);
    }
  }
}

/// The icon for a device, read from the name it was given (the server keeps no platform).
IconData deviceIconFor(String name) {
  final n = name.toLowerCase();
  if (n.contains('iphone') || n.contains('android') || n.contains('phone')) {
    return Icons.smartphone_outlined;
  }
  if (n.contains('ipad') || n.contains('tablet')) return Icons.tablet_mac_outlined;
  if (n.contains('mac') || n.contains('laptop') || n.contains('book')) {
    return Icons.laptop_mac_outlined;
  }
  if (n.contains('windows') || n.contains('linux') || n.contains('desktop') || n.contains('pc')) {
    return Icons.desktop_windows_outlined;
  }
  if (n.contains('chrome') || n.contains('firefox') || n.contains('safari') || n.contains('web') || n.contains('browser')) {
    return Icons.language;
  }
  return Icons.devices_outlined;
}

/// The device list, given its data. Public so it can be tested without an app.
class DevicesView extends StatelessWidget {
  const DevicesView({
    super.key,
    required this.devices,
    required this.pending,
    required this.onReview,
    required this.onRemove,
    required this.onNewRecoveryKey,
  });

  final List<DeviceDto> devices;
  final List<PendingLink> pending;
  final ValueChanged<PendingLink> onReview;
  final ValueChanged<DeviceDto> onRemove;
  final VoidCallback onNewRecoveryKey;

  /// The last approved device cannot be removed here; removing it would lock the account.
  bool _canRemove(DeviceDto d) {
    final approved = devices.where((x) => x.status == 'approved').length;
    return !(d.current && approved <= 1);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: YapLayout.maxContentWidth),
        child: ListView(
          padding: const EdgeInsets.only(bottom: YapSpace.xxxl),
          children: [
            for (final link in pending)
              Padding(
                padding: const EdgeInsets.fromLTRB(YapSpace.lg, YapSpace.lg, YapSpace.lg, 0),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: c.accentSoft,
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(YapSpace.lg),
                    child: Row(
                      children: [
                        ExcludeSemantics(
                          child: Icon(Icons.devices_other_outlined, color: c.onAccentSoft),
                        ),
                        const SizedBox(width: YapSpace.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                DevicesStrings.wantsToJoin(link.name),
                                style: theme.textTheme.titleSmall?.copyWith(color: c.onAccentSoft),
                              ),
                              const SizedBox(height: YapSpace.xxs),
                              Text(
                                DevicesStrings.compareAndApprove,
                                style: theme.textTheme.bodySmall?.copyWith(color: c.onAccentSoft),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: YapSpace.sm),
                        FilledButton(
                          onPressed: () => onReview(link),
                          child: const Text(DevicesStrings.review),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            SettingsGroup(
              header: DevicesStrings.yourDevices,
              children: [
                for (final d in devices)
                  SettingsRow(
                    title: d.name,
                    subtitle: d.status == 'pending'
                        ? DevicesStrings.waiting
                        : DevicesStrings.approved,
                    icon: deviceIconFor(d.name),
                    tone: d.current ? SettingsTone.accent : SettingsTone.muted,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (d.current) ...[
                          PillBadge(label: DevicesStrings.thisDevice, background: c.accentSoft, foreground: c.onAccentSoft),
                          const SizedBox(width: YapSpace.xs),
                        ],
                        if (_canRemove(d))
                          IconButton(
                            tooltip: d.current
                                ? DevicesStrings.removeThisDevice
                                : DevicesStrings.removeDevice(d.name),
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => onRemove(d),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
            SettingsGroup(
              footer: DevicesStrings.removedDeviceNote,
              children: [
                SettingsRow(
                  title: DevicesStrings.newRecoveryKey,
                  subtitle: DevicesStrings.oldKeyStops,
                  icon: Icons.key_outlined,
                  tone: SettingsTone.warning,
                  onTap: onNewRecoveryKey,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Confirms removing a device, as a bottom sheet. Cancel is a visible button; Remove uses the danger colour.
class RemoveDeviceSheet extends StatelessWidget {
  const RemoveDeviceSheet({super.key, required this.device});
  final DeviceDto device;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    final d = device;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          YapSpace.lg,
          YapSpace.xs,
          YapSpace.lg,
          YapSpace.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                d.current
                    ? DevicesStrings.removeThisDeviceQuestion
                    : DevicesStrings.removeDeviceQuestion(d.name),
                style: theme.textTheme.titleLarge,
              ),
            ),
            const SizedBox(height: YapSpace.sm),
            Text(
              d.current
                  ? DevicesStrings.removeThisDeviceBody
                  : DevicesStrings.removeOtherBody,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: YapSpace.xl),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: YapSpace.sm,
              runSpacing: YapSpace.sm,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text(DevicesStrings.cancel),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: c.danger,
                    foregroundColor: c.onDanger,
                  ),
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text(DevicesStrings.remove),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
