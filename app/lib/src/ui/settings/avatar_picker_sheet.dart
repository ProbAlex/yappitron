// Sheet for viewing, choosing, taking, or removing the person's profile picture.

import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../state/app_state.dart';
import '../../state/avatar_encoder.dart';
import '../browser_photos.dart';
import '../strings/settings.dart';
import '../theme/theme.dart';
import '../theme/widgets.dart';
import '../theme/yap_sheet.dart';

/// Photo formats accepted when choosing a profile picture in the browser.
const _avatarAccept = 'image/*,image/heic,image/heif,.heic,.heif';

/// Opens the profile picture sheet via [YapSheet.show].
Future<void> showAvatarPickerSheet(BuildContext context, YapApp app) {
  return YapSheet.show<void>(
    context,
    builder: (_) => AvatarPickerSheet(app: app),
  );
}

class AvatarPickerSheet extends StatefulWidget {
  AvatarPickerSheet({super.key, required YapApp app})
      : username = app.username ?? '',
        avatarChanges = app.avatarChanges,
        hasOwnAvatar = (() => app.hasOwnAvatar),
        onSave = app.setOwnAvatar,
        onRemove = app.removeOwnAvatar,
        pickBytes = null;

  @visibleForTesting
  const AvatarPickerSheet.custom({
    super.key,
    required this.username,
    required this.avatarChanges,
    required this.hasOwnAvatar,
    required this.onSave,
    required this.onRemove,
    this.pickBytes,
  });

  final String username;
  final Listenable avatarChanges;
  final bool Function() hasOwnAvatar;
  final Future<void> Function(Uint8List rawBytes) onSave;
  final Future<void> Function() onRemove;

  /// Optional test hook overriding native/web image pickers.
  final Future<Uint8List?> Function({required bool camera})? pickBytes;

  @override
  State<AvatarPickerSheet> createState() => _AvatarPickerSheetState();
}

class _AvatarPickerSheetState extends State<AvatarPickerSheet> {
  static const double _previewSize = 112;

  bool _busy = false;
  bool _picking = false;
  String? _error;

  bool _canTakePhoto(BuildContext context) {
    final touchPlatform =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (touchPlatform) return true;
    return kIsWeb && ScreenClass.of(context) == ScreenClass.compact;
  }

  Future<Uint8List?> _acquireBytes({required bool camera}) async {
    if (widget.pickBytes != null) {
      return widget.pickBytes!(camera: camera);
    }
    if (kIsWeb) {
      // Called synchronously on tap before any await so browser user-activation holds.
      final picks = await pickPhotosInBrowser(
        accept: camera ? 'image/*' : _avatarAccept,
        capture: camera,
        multiple: false,
      );
      if (picks.isEmpty) return null;
      return picks.first.bytes;
    }
    final isMobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (isMobile) {
      final file = await ImagePicker().pickImage(
        source: camera ? ImageSource.camera : ImageSource.gallery,
      );
      if (file == null) return null;
      if (await file.length() > maxAvatarInputBytes) {
        throw ApiException(0, SettingsStrings.avatarTooLarge);
      }
      return file.readAsBytes();
    }
    final file = await FilePicker.pickFile(type: FileType.image);
    if (file == null) return null;
    final length = file.lengthSync() ?? await file.length() ?? 0;
    if (length > maxAvatarInputBytes) {
      throw ApiException(0, SettingsStrings.avatarTooLarge);
    }
    return file.readAsBytes();
  }

  Future<void> _choose({required bool camera}) async {
    if (_busy || _picking) return;
    _picking = true;
    final Uint8List? bytes;
    try {
      bytes = await _acquireBytes(camera: camera);
    } on ApiException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.message.trim().isEmpty
              ? SettingsStrings.avatarSaveFailed
              : e.message,
        );
      }
      return;
    } catch (_) {
      if (mounted) {
        setState(() => _error = SettingsStrings.avatarSaveFailed);
      }
      return;
    } finally {
      _picking = false;
    }
    if (bytes == null || bytes.isEmpty || !mounted) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSave(bytes);
    } on ApiException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.message.trim().isEmpty
              ? SettingsStrings.avatarSaveFailed
              : e.message,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = SettingsStrings.avatarSaveFailed);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove() async {
    if (_busy || _picking) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onRemove();
    } on ApiException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.message.trim().isEmpty
              ? SettingsStrings.avatarRemoveFailed
              : e.message,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = SettingsStrings.avatarRemoveFailed);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.yap;
    final theme = Theme.of(context);
    final showCamera = _canTakePhoto(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        YapSpace.lg,
        YapSpace.sm,
        YapSpace.lg,
        YapSpace.lg,
      ),
      child: ListenableBuilder(
        listenable: widget.avatarChanges,
        builder: (context, _) {
          final hasPhoto = widget.hasOwnAvatar();
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  SettingsStrings.profilePictureTitle,
                  style: theme.textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: YapSpace.lg),
              Center(
                child: SizedBox(
                  width: _previewSize,
                  height: _previewSize,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      YapAvatar(
                        name: widget.username,
                        size: _previewSize,
                      ),
                      if (_busy)
                        Positioned.fill(
                          child: ClipOval(
                            child: ColoredBox(
                              color: c.scrim,
                              child: Center(
                                child: SizedBox(
                                  width: 28,
                                  height: 28,
                                  child: const CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: YapSpace.md),
              Text(
                SettingsStrings.profilePicturePrivacy,
                style: theme.textTheme.bodySmall?.copyWith(color: c.textMuted),
                textAlign: TextAlign.center,
              ),
              if (_error != null) ...[
                const SizedBox(height: YapSpace.md),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _error!,
                    style: theme.textTheme.bodySmall?.copyWith(color: c.danger),
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
              const SizedBox(height: YapSpace.xl),
              FilledButton.icon(
                onPressed: _busy ? null : () => _choose(camera: false),
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text(SettingsStrings.choosePhoto),
              ),
              if (showCamera) ...[
                const SizedBox(height: YapSpace.sm),
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _choose(camera: true),
                  icon: const Icon(Icons.photo_camera_outlined),
                  label: const Text(SettingsStrings.takePhoto),
                ),
              ],
              if (hasPhoto) ...[
                const SizedBox(height: YapSpace.sm),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: c.danger),
                  onPressed: _busy ? null : _remove,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text(SettingsStrings.removePhoto),
                ),
              ],
              const SizedBox(height: YapSpace.xs),
              TextButton(
                onPressed: _busy ? null : () => Navigator.of(context).pop(),
                child: const Text(SettingsStrings.done),
              ),
            ],
          );
        },
      ),
    );
  }
}
