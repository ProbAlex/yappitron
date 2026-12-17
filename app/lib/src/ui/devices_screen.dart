import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import 'link_screen.dart';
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

  YapApp get app => widget.app;

  void _reload() => setState(() => _devices = app.listDevices());

  void _snack(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(DevicesStrings.title)),
      body: ListenableBuilder(
        listenable: app,
        builder: (context, _) => FutureBuilder<List<DeviceDto>>(
          future: _devices,
          builder: (context, snap) {
            if (snap.hasError) {
              final e = snap.error;
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(YapSpace.xl),
                  child: Text(
                    e is ApiException ? e.message : '$e',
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
    final tiles = <Widget>[
      for (final link in pending)
        Padding(
          padding: const EdgeInsets.fromLTRB(
            YapSpace.lg,
            YapSpace.lg,
            YapSpace.lg,
            0,
          ),
          child: YapCard(
            child: Row(
              children: [
                ExcludeSemantics(
                  child: Icon(Icons.devices_other_outlined, color: c.accent),
                ),
                const SizedBox(width: YapSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        DevicesStrings.wantsToJoin(link.name),
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: YapSpace.xxs),
                      Text(
                        DevicesStrings.compareAndApprove,
                        style: theme.textTheme.bodySmall,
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
      const YapSectionHeader(title: DevicesStrings.yourDevices),
      for (final d in devices)
        ListTile(
          leading: Icon(
            d.status == 'pending'
                ? Icons.hourglass_top_outlined
                : Icons.devices_outlined,
          ),
          title: Text(d.name),
          subtitle: Text(
            d.current
                ? DevicesStrings.thisDevice
                : d.status == 'pending'
                ? DevicesStrings.waiting
                : DevicesStrings.approved,
          ),
          trailing: _canRemove(d)
              ? IconButton(
                  tooltip: d.current
                      ? DevicesStrings.removeThisDevice
                      : DevicesStrings.removeDevice(d.name),
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => onRemove(d),
                )
              : null,
        ),
      Divider(
        height: YapSpace.xxl,
        indent: YapSpace.lg,
        endIndent: YapSpace.lg,
        color: c.divider,
      ),
      ListTile(
        leading: const Icon(Icons.key_outlined),
        title: const Text(DevicesStrings.newRecoveryKey),
        subtitle: const Text(DevicesStrings.oldKeyStops),
        onTap: onNewRecoveryKey,
      ),
      Padding(
        padding: const EdgeInsets.all(YapSpace.lg),
        child: Text(
          DevicesStrings.removedDeviceNote,
          style: theme.textTheme.bodySmall,
        ),
      ),
    ];
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: YapLayout.maxContentWidth),
        child: ListView(
          padding: const EdgeInsets.only(bottom: YapSpace.xl),
          children: tiles,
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
    return Padding(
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
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text(DevicesStrings.cancel),
              ),
              const SizedBox(width: YapSpace.sm),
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
    );
  }
}
