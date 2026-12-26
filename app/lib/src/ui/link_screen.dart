import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import 'auth_layout.dart';
import 'strings/link.dart';
import 'theme/theme.dart';

/// Shown when this device is signed in but cannot read anything yet: it is waiting for another
/// of the account's devices to approve it, or it needs the recovery key to get the history key.
class LinkScreen extends StatelessWidget {
  const LinkScreen({super.key, required this.app});
  final YapApp app;

  @override
  Widget build(BuildContext context) {
    return LinkView(
      restoring: app.needsHistoryKey,
      fingerprint: app.linkFingerprint,
      onRecovery: () => showRecoveryEntryDialog(context, app),
      onLogout: app.logout,
    );
  }
}

/// The waiting and restoring layout, given its data. Public so it can be tested without an app.
class LinkView extends StatelessWidget {
  const LinkView({
    super.key,
    required this.restoring,
    required this.onRecovery,
    required this.onLogout,
    this.fingerprint,
  });

  final bool restoring;

  /// The code this device shows so the other device can compare it. Null until it is known.
  final String? fingerprint;
  final VoidCallback onRecovery;
  final VoidCallback onLogout;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    return AuthFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.accentSoft,
                shape: BoxShape.circle,
              ),
              child: ExcludeSemantics(
                child: Icon(
                  restoring ? Icons.key_outlined : Icons.devices_other_outlined,
                  size: 28,
                  color: c.onAccentSoft,
                ),
              ),
            ),
          ),
          const SizedBox(height: YapSpace.lg),
          Semantics(
            header: true,
            child: Text(
              restoring
                  ? LinkStrings.restoreHistoryKey
                  : LinkStrings.approveThisDevice,
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall,
            ),
          ),
          const SizedBox(height: YapSpace.lg),
          if (restoring)
            Text(
              LinkStrings.restoreBody,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            )
          else ...[
            Text(
              LinkStrings.newDeviceBody,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: YapSpace.xl),
            Text(LinkStrings.steps, style: theme.textTheme.bodyMedium),
            const SizedBox(height: YapSpace.md),
            FingerprintCode(code: fingerprint),
            const SizedBox(height: YapSpace.md),
            Text(
              LinkStrings.compareCodes,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: YapSpace.xl),
            const _Waiting(),
          ],
          const SizedBox(height: YapSpace.xl),
          OutlinedButton.icon(
            icon: const Icon(Icons.key_outlined),
            label: Text(
              restoring
                  ? LinkStrings.enterRecoveryKey
                  : LinkStrings.lostOtherDevices,
            ),
            onPressed: onRecovery,
          ),
          const SizedBox(height: YapSpace.lg),
          Divider(color: c.divider),
          Align(
            child: TextButton(
              onPressed: onLogout,
              style: TextButton.styleFrom(foregroundColor: c.danger),
              child: const Text(LinkStrings.logOut),
            ),
          ),
        ],
      ),
    );
  }
}

class _Waiting extends StatelessWidget {
  const _Waiting();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: LinkStrings.waitingForApproval,
      child: ExcludeSemantics(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: context.yap.accent,
              ),
            ),
            const SizedBox(width: YapSpace.sm),
            Flexible(
              child: Text(
                LinkStrings.waitingForApproval,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A device code, large in the monospace token style. The five groups wrap onto a second row on
/// narrow screens, so the code never scrolls sideways. The full code is read as one string.
class FingerprintCode extends StatelessWidget {
  const FingerprintCode({super.key, required this.code});

  /// Null while the code is not known yet.
  final String? code;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final value = code;
    final groups = value == null ? const <String>[] : value.split('-');
    final style = yapMonoStyle.copyWith(
      fontSize: 22,
      height: 1.4,
      color: c.text,
    );
    return Semantics(
      label: value == null
          ? LinkStrings.waitingForApproval
          : '${LinkStrings.deviceCodeLabel} $value',
      child: ExcludeSemantics(
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(
            vertical: YapSpace.lg,
            horizontal: YapSpace.md,
          ),
          decoration: BoxDecoration(
            color: c.surfaceRaised,
            borderRadius: BorderRadius.circular(YapRadius.md),
            border: Border.all(color: c.divider),
          ),
          child: groups.isEmpty
              ? Text('...', textAlign: TextAlign.center, style: style)
              : Wrap(
                  alignment: WrapAlignment.center,
                  spacing: YapSpace.md,
                  runSpacing: YapSpace.sm,
                  children: [for (final g in groups) Text(g, style: style)],
                ),
        ),
      ),
    );
  }
}

/// The recovery key entry dialog. Restores the history key, or replaces the account's keys.
Future<void> showRecoveryEntryDialog(BuildContext context, YapApp app) async {
  final controller = TextEditingController();
  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _RecoveryEntryDialog(
        restoring: app.needsHistoryKey,
        controller: controller,
        onSubmit: (text) async {
          if (app.needsHistoryKey) {
            await app.restoreHistoryKey(text);
          } else {
            await app.recoverWithKey(text);
          }
        },
      ),
    );
  } finally {
    controller.dispose();
  }
}

class _RecoveryEntryDialog extends StatefulWidget {
  const _RecoveryEntryDialog({
    required this.restoring,
    required this.controller,
    required this.onSubmit,
  });

  final bool restoring;
  final TextEditingController controller;
  final Future<void> Function(String text) onSubmit;

  @override
  State<_RecoveryEntryDialog> createState() => _RecoveryEntryDialogState();
}

class _RecoveryEntryDialogState extends State<_RecoveryEntryDialog> {
  String? _error;
  bool _busy = false;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSubmit(widget.controller.text);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Something went wrong. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      insetPadding: dialogInsetFor(context),
      title: const Text(LinkStrings.recoveryKey),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.restoring
                ? LinkStrings.enterRecoveryKeyRestore
                : LinkStrings.enterRecoveryKeyReplace,
          ),
          const SizedBox(height: YapSpace.lg),
          TextField(
            controller: widget.controller,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            minLines: 2,
            maxLines: 3,
            style: yapMonoStyle,
            decoration: InputDecoration(
              labelText: LinkStrings.recoveryKey,
              hintText: LinkStrings.recoveryKeyHint,
              errorText: _error,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text(LinkStrings.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_busy) ...[
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: context.yap.onAccent,
                  ),
                ),
                const SizedBox(width: YapSpace.sm),
              ],
              const Text(LinkStrings.restore),
            ],
          ),
        ),
      ],
    );
  }
}

/// Insets for a dialog: nearly the full width on phones, the default margin elsewhere.
EdgeInsets dialogInsetFor(BuildContext context) =>
    ScreenClass.of(context) == ScreenClass.compact
    ? const EdgeInsets.symmetric(
        horizontal: YapSpace.gutter,
        vertical: YapSpace.xl,
      )
    : const EdgeInsets.all(YapSpace.xl);

/// The recovery key is shown once; the person must confirm they saved it.
Future<void> showRecoveryKeyDialog(
  BuildContext context,
  YapApp app,
  String key,
) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => RecoveryKeyDialog(
      recoveryKey: key,
      onContinue: () {
        app.recoveryKeyShown();
        Navigator.pop(context);
      },
    ),
  );
}

/// The one-time recovery key, with copy and a confirmation checkbox that gates Continue.
class RecoveryKeyDialog extends StatefulWidget {
  const RecoveryKeyDialog({
    super.key,
    required this.recoveryKey,
    required this.onContinue,
  });

  final String recoveryKey;
  final VoidCallback onContinue;

  @override
  State<RecoveryKeyDialog> createState() => _RecoveryKeyDialogState();
}

class _RecoveryKeyDialogState extends State<RecoveryKeyDialog> {
  bool _saved = false;
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    return AlertDialog(
      insetPadding: dialogInsetFor(context),
      title: const Text(LinkStrings.saveRecoveryKey),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            LinkStrings.recoveryKeyWarning,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: YapSpace.sm),
          Text(
            LinkStrings.recoveryKeyStoreHint,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: YapSpace.lg),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(YapSpace.md),
            decoration: BoxDecoration(
              color: c.surfaceRaised,
              borderRadius: BorderRadius.circular(YapRadius.sm),
              border: Border.all(color: c.divider),
            ),
            child: SelectableText(
              widget.recoveryKey,
              style: yapMonoStyle,
              textAlign: TextAlign.center,
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              icon: Icon(_copied ? Icons.check : Icons.copy_outlined, size: 18),
              label: Text(_copied ? LinkStrings.copied : LinkStrings.copy),
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: widget.recoveryKey),
                );
                if (mounted) setState(() => _copied = true);
              },
            ),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _saved,
            onChanged: (v) => setState(() => _saved = v ?? false),
            title: const Text(LinkStrings.savedRecoveryKey),
          ),
        ],
      ),
      actions: [
        FilledButton(
          onPressed: _saved ? widget.onContinue : null,
          child: const Text(LinkStrings.continueButton),
        ),
      ],
    );
  }
}

/// Review a new device that asked to join: compare the code, then approve or reject.
Future<void> showApprovalDialog(
  BuildContext context,
  YapApp app,
  PendingLink link,
) async {
  final preview = app.prepareApproval(link);
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _ApprovalDialog(
      name: link.name,
      preview: preview,
      onReject: () => app.rejectLink(link),
      onApprove: (data) => app.approve(data),
    ),
  );
}

class _ApprovalDialog extends StatefulWidget {
  const _ApprovalDialog({
    required this.name,
    required this.preview,
    required this.onReject,
    required this.onApprove,
  });

  final String name;
  final Future<ApprovalPreview> preview;
  final Future<void> Function() onReject;
  final Future<void> Function(ApprovalPreview data) onApprove;

  @override
  State<_ApprovalDialog> createState() => _ApprovalDialogState();
}

class _ApprovalDialogState extends State<_ApprovalDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _reject() async {
    try {
      await widget.onReject();
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Something went wrong. Try again.');
    }
  }

  Future<void> _approve(ApprovalPreview data) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onApprove(data);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Something went wrong. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.yap;
    return FutureBuilder<ApprovalPreview>(
      future: widget.preview,
      builder: (context, snap) {
        final data = snap.data;
        final Widget body;
        if (snap.hasError) {
          final e = snap.error;
          body = Text(
            e is ApiException && e.message.trim().isNotEmpty
                ? e.message
                : 'Something went wrong. Check your connection and try again.',
            style: TextStyle(color: c.danger),
          );
        } else if (data == null) {
          body = const Padding(
            padding: EdgeInsets.all(YapSpace.xl),
            child: Center(child: CircularProgressIndicator()),
          );
        } else {
          body = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                LinkStrings.checkCodeOnNewDevice,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: YapSpace.lg),
              FingerprintCode(code: data.fingerprint),
              const SizedBox(height: YapSpace.lg),
              Text(
                LinkStrings.approveWarning,
                style: theme.textTheme.bodyMedium,
              ),
            ],
          );
        }
        return AlertDialog(
          insetPadding: dialogInsetFor(context),
          title: Text(LinkStrings.approveTitle(widget.name)),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              body,
              if (_error != null) ...[
                const SizedBox(height: YapSpace.md),
                InlineError(message: _error!),
              ],
            ],
          ),
          actions: [
            if (data != null)
              TextButton(
                onPressed: _busy ? null : _reject,
                child: Text(
                  LinkStrings.reject,
                  style: TextStyle(color: c.danger),
                ),
              ),
            TextButton(
              onPressed: _busy ? null : () => Navigator.pop(context),
              child: const Text(LinkStrings.notNow),
            ),
            if (data != null)
              FilledButton(
                onPressed: _busy ? null : () => _approve(data),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_busy) ...[
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: c.onAccent,
                        ),
                      ),
                      const SizedBox(width: YapSpace.sm),
                    ],
                    const Text(LinkStrings.codesMatchApprove),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}
