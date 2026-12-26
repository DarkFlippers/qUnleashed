import 'dart:async';

import '../../../../services/localization/l10n.dart';

import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../../components/icon.dart';
import '../../../../components/navigation.dart';
import '../../../../theme/theme.dart';
import '../../../../components/notification.dart';
import '../../editor/open.dart';
import '../../../../components/archive/models/pin.dart';
import '../../map/page.dart';
import '../controller.dart';
import '../../emulate/page.dart';
import '../../browser/page.dart';
import '../../browser/share_remote_file.dart';
import '../../../../components/archive/category.dart';
import '../../../../components/archive/models/key.dart';
import '../../../../services/home_widget/service.dart';
import '../../../../services/location/scope.dart';
import '../../../../services/logging.dart';
import '../../../../services/storage/picker_memory.dart';
import '../../widgets/actions_sheet.dart';
import '../../../devices/device_scope.dart';
import '../failure_toast.dart';

/// Builds the archive-specific action set for an [ArchiveKey] and presents it
/// through the shared [ActionsSheet], so the file manager and the category
/// pages render the exact same "actions" UI.
class KeyActionsSheet {
  const KeyActionsSheet._();

  static Future<void> show(
    BuildContext context,
    ArchiveController controller,
    ArchiveKey key, {
    VoidCallback? onRename,
    VoidCallback? onDuplicate,
    VoidCallback? onToggleFavorite,
  }) async {
    final canShowOnMap = await _hasCoordinates(key);
    if (!context.mounted) return;

    final leading = QIconBadge(
      asset: key.asset,
      color: key.category.color,
      iconSize: 22,
    );

    final actions = _buildActions(
      context,
      controller,
      key,
      canShowOnMap: canShowOnMap,
      onRename: onRename,
      onDuplicate: onDuplicate,
      onToggleFavorite: onToggleFavorite,
    );

    await ActionsSheet.show(
      context,
      leading: leading,
      title: key.name,
      subtitle: key.remotePath,
      actions: actions,
    );
  }

  static List<ActionItem> _buildActions(
    BuildContext context,
    ArchiveController controller,
    ArchiveKey k, {
    required bool canShowOnMap,
    VoidCallback? onRename,
    VoidCallback? onDuplicate,
    VoidCallback? onToggleFavorite,
  }) {
    final connected = controller.isConnected;
    final actions = <ActionItem>[];

    if (onRename != null) {
      actions.add(
        ActionItem(
          icon: Icons.edit_outlined,
          label: context.l10n.fmRename,
          onTap: onRename,
        ),
      );
    }
    if (onDuplicate != null) {
      actions.add(
        ActionItem(
          icon: Icons.copy_outlined,
          label: context.l10n.archiveDuplicate,
          onTap: onDuplicate,
        ),
      );
    }
    if (onToggleFavorite != null) {
      final isFav = k.favorite;
      actions.add(
        ActionItem(
          icon: isFav ? Icons.star_rounded : Icons.star_outline_rounded,
          label: isFav ? context.l10n.archiveUnstar : context.l10n.archiveStar,
          onTap: onToggleFavorite,
        ),
      );
    }

    if (k.state == ArchiveKeyState.deleted) {
      actions.add(
        ActionItem(
          icon: Icons.restore,
          label: context.l10n.archiveRestore,
          onTap: () async {
            // No pre-check of its own. The controller refuses a restore with
            // no device and records that it did (#374); refusing here first
            // showed the same sentence and kept nothing, which is the gap the
            // issue is about - on the path a user is most likely to take.
            await controller.restoreKey(k);
            if (!context.mounted) return;
            reportArchiveFailure(
              context,
              controller.lastFailure,
              context.l10n.archiveRestoreFailed,
            );
          },
        ),
      );
    }
    if (!k.isDeleted && k.category.emulatable) {
      actions.add(
        ActionItem(
          icon: k.hasExtensionApp ? Icons.open_in_new : Icons.play_arrow,
          label: k.hasExtensionApp
              ? context.l10n.fileOpenOnFlipper
              : context.l10n.fileEmulate,
          onTap: () => emulateOnFlipper(context, k),
        ),
      );
    }
    if (!k.isDeleted &&
        HomeWidgetService.instance.supported &&
        k.launchMethod == LaunchMethod.rpc) {
      actions.add(
        ActionItem(
          icon: Icons.add_to_home_screen,
          label: context.l10n.homeWidgetPin,
          onTap: () => _pinToHomeScreen(context, k),
        ),
      );
    }
    if (!k.isDeleted && k.category.plottable) {
      actions.add(
        ActionItem(
          icon: Icons.show_chart,
          label: context.l10n.archivePlotter,
          onTap: () => _openInPlotter(context, controller, k),
        ),
      );
    }
    if (canShowOnMap) {
      actions.add(
        ActionItem(
          icon: Icons.map_outlined,
          label: context.l10n.settingsMapTitle,
          onTap: () => _openOnMap(context, k),
        ),
      );
    } else if (k.inLocal && (k.localPath?.isNotEmpty ?? false)) {
      actions.add(
        ActionItem(
          icon: Icons.add_location_alt_outlined,
          label: context.l10n.settingsMapTitle,
          onTap: () => _pickLocation(context, k),
        ),
      );
    }
    final hasLocal = k.inLocal && (k.localPath?.isNotEmpty ?? false);
    final isImage = const {
      'png',
      'gif',
      'bm',
    }.contains(k.extension.toLowerCase());
    if (k.onDevice && connected) {
      actions.add(
        ActionItem(
          icon: Icons.folder_open,
          label: context.l10n.archiveReveal,
          onTap: () => _openInFileManager(context, k),
        ),
      );
    }
    if ((k.onDevice && connected) || (hasLocal && !isImage)) {
      actions.add(
        ActionItem(
          icon: Icons.edit_note,
          label: context.l10n.fileEdit,
          onTap: () => _openInEditor(context, controller, k),
        ),
      );
    }
    final shareIcon = isShareSupported ? Icons.ios_share : Icons.content_copy;
    final shareLabel = isShareSupported
        ? context.l10n.shareShare
        : context.l10n.fmCopy;
    if (hasLocal || (k.onDevice && connected)) {
      actions.add(
        ActionItem(
          icon: Icons.download_outlined,
          label: context.l10n.fmDownload,
          onTap: () => _download(context, controller, k),
        ),
      );
    }
    if (hasLocal) {
      actions.add(
        ActionItem(
          icon: shareIcon,
          label: shareLabel,
          onTap: () => shareLocalFile(context, k.localPath!),
        ),
      );
    } else if (k.onDevice && connected) {
      actions.add(
        ActionItem(
          icon: shareIcon,
          label: shareLabel,
          onTap: () => _shareFromDevice(context, controller, k),
        ),
      );
    }

    actions.addAll(deleteActions(context, controller, [k]));

    return actions;
  }

  /// The single source of truth for the "Delete local" / "Delete remote"
  /// actions, shared by the single-file menu and the multi-select sheet. Each
  /// button is shown only when it applies to [keys] and runs its own
  /// confirmation before deleting; [onDone] fires after a confirmed delete.
  static List<ActionItem> deleteActions(
    BuildContext context,
    ArchiveController controller,
    List<ArchiveKey> keys, {
    VoidCallback? onDone,
  }) {
    if (keys.isNotEmpty && keys.every((k) => k.isDeleted)) {
      return [
        ActionItem(
          icon: Icons.delete_forever,
          label: context.l10n.commonDelete,
          destructive: true,
          onTap: () => confirmAndDelete(
            context,
            controller,
            keys,
            local: true,
            remote: false,
            onDone: onDone,
          ),
        ),
      ];
    }

    final canDeleteLocal = keys.any((k) => k.hasLocalFile);
    final canDeleteRemote =
        controller.isConnected && keys.any((k) => !k.isDeleted);
    return [
      if (canDeleteLocal)
        ActionItem(
          icon: Icons.phonelink_erase_outlined,
          label: context.l10n.archiveDeleteLocal,
          destructive: true,
          onTap: () => confirmAndDelete(
            context,
            controller,
            keys,
            local: true,
            remote: false,
            onDone: onDone,
          ),
        ),
      if (canDeleteRemote)
        ActionItem(
          icon: Icons.delete_forever,
          label: context.l10n.archiveDeleteRemote,
          destructive: true,
          onTap: () => confirmAndDelete(
            context,
            controller,
            keys,
            local: false,
            remote: true,
            onDone: onDone,
          ),
        ),
    ];
  }

  /// Opens [k] on the connected Flipper. Public so the file manager can reuse
  /// the exact same emulation entry point for matching files.
  static void emulateOnFlipper(BuildContext context, ArchiveKey k) {
    final client = DeviceScope.clientOf(context);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => EmulatePage(flipperKey: k, client: client),
      ),
    );
  }

  static Future<void> _pinToHomeScreen(
    BuildContext context,
    ArchiveKey k,
  ) async {
    final shown = await HomeWidgetService.instance.pin(
      WidgetKey.fromArchiveKey(k),
    );
    if (shown || !context.mounted) return;
    context.showNotification(
      context.l10n.homeWidgetPinUnsupported,
      type: QNotificationType.error,
    );
  }

  /// The bytes of [k]: its local copy, or the connected Flipper's when there
  /// is no copy or it cannot be read.
  ///
  /// Null bytes come with the reason of the last read that ran, and with none
  /// when no read did: the copy is gone, and the Flipper is not connected or
  /// does not have the key. [ArchiveController.lastFailure] is looked at only
  /// after `readKeyBytes`, which clears it: until then it holds whatever the
  /// *previous* action failed with, and a stale excuse on a fresh message is
  /// worse than no excuse at all. #110.
  static Future<({List<int>? bytes, String? reason})> _readKey(
    ArchiveController controller,
    ArchiveKey k,
  ) async {
    String? reason;
    final localPath = k.localPath;
    if (localPath != null && localPath.isNotEmpty) {
      try {
        final file = io.File(localPath);
        if (await file.exists()) {
          return (bytes: await file.readAsBytes(), reason: null);
        }
      } on io.FileSystemException catch (e) {
        // Logged even when the Flipper's copy is used instead, because nothing
        // on screen says that this one could not be read.
        LogService.warn('[Archive] local ${k.remotePath} unreadable: $e');
        reason = failureReason(e);
      }
    }
    if (!k.onDevice || !controller.isConnected) {
      return (bytes: null, reason: reason);
    }
    final bytes = await controller.readKeyBytes(k);
    return (bytes: bytes, reason: controller.lastFailure);
  }

  static Future<void> _openInPlotter(
    BuildContext context,
    ArchiveController controller,
    ArchiveKey k,
  ) async {
    final (:bytes, :reason) = await _readKey(controller, k);
    if (!context.mounted) return;
    if (bytes == null) {
      context.showNotification(
        withArchiveReason(
          context,
          context.l10n.archiveCouldNotRead(k.fileName),
          reason,
        ),
        type: QNotificationType.error,
      );
      return;
    }
    unawaited(
      openRoute(
        context,
        AppRoute.plotter,
        args: PlotterArgs(bytes: Uint8List.fromList(bytes), name: k.fileName),
      ),
    );
  }

  static Future<void> _openInEditor(
    BuildContext context,
    ArchiveController controller,
    ArchiveKey k,
  ) async {
    if (const {'png', 'gif', 'bm'}.contains(k.extension.toLowerCase())) {
      unawaited(
        openRoute(
          context,
          AppRoute.pixelEditor,
          args: PixelEditorArgs(
            remotePath: k.remotePath,
            client: controller.client,
          ),
        ),
      );
      return;
    }
    if (k.onDevice && controller.isConnected) {
      await openRemoteFileInEditor(
        context,
        remotePath: k.remotePath,
        download: () => controller.downloadKeyToCache(k),
        upload: (bytes) => controller.writeKeyBytes(k, bytes),
        failureReason: () => controller.lastFailure,
        onRun: k.extension.toLowerCase() == 'js'
            ? () => emulateOnFlipper(context, k)
            : null,
      );
      return;
    }
    final localPath = k.localPath;
    if (localPath == null || localPath.isEmpty) return;
    await openLocalFileInEditor(
      context,
      localPath: localPath,
      title: k.fileName,
    );
  }

  static Future<void> _shareFromDevice(
    BuildContext context,
    ArchiveController controller,
    ArchiveKey k,
  ) async {
    final path = await controller.downloadKeyToCache(k);
    if (!context.mounted) return;
    if (path == null) {
      context.showNotification(
        withArchiveReason(
          context,
          context.l10n.fmDownloadFailed,
          controller.lastFailure,
        ),
        type: QNotificationType.error,
      );
      return;
    }
    await shareLocalFile(context, path);
  }

  /// The keys whose save has not finished, by path, and the page each is on.
  static final _downloading = <String, BuildContext>{};

  static Future<void> _download(
    BuildContext context,
    ArchiveController controller,
    ArchiveKey k,
  ) async {
    final path = k.remotePath;
    // A save whose page is gone opens no picker, so it refuses none.
    if (refusesSecondTap && (_downloading[path]?.mounted ?? false)) return;
    final Object page = _downloading[path] = context;
    try {
      await _saveToDisk(context, controller, k);
    } finally {
      if (identical(_downloading[path], page)) _downloading.remove(path);
    }
  }

  static Future<void> _saveToDisk(
    BuildContext context,
    ArchiveController controller,
    ArchiveKey k,
  ) async {
    final (:bytes, :reason) = await _readKey(controller, k);
    if (!context.mounted) return;
    if (bytes == null) {
      context.showNotification(
        withArchiveReason(context, context.l10n.fmDownloadFailed, reason),
        type: QNotificationType.error,
      );
      return;
    }

    final title = context.l10n.archiveSaveOne(k.fileName);
    final start = await pickerStart(PickerPlace.disk);
    if (!context.mounted) return;
    Uri? savedTo;
    try {
      savedTo = await FilePicker.saveFile(
        dialogTitle: title,
        fileName: k.fileName,
        bytes: Uint8List.fromList(bytes),
        initialDirectory: start,
      );
    } catch (e) {
      if (context.mounted) {
        context.showNotification(
          context.l10n.archiveSaveUnsupported,
          type: QNotificationType.error,
        );
      }
      return;
    }
    // `saveFile` answers a `Uri` since 13.0.0, where it was a path. Only a
    // `file:` one names something `dart:io` can open - Android hands back a
    // `content:` URI, which is also the platform that has already written the
    // bytes itself.
    if (savedTo == null || savedTo.scheme != 'file') return;
    final savedPath = savedTo.toFilePath();
    await rememberPickedFile(PickerPlace.disk, savedPath);
    final isDesktop =
        io.Platform.isWindows || io.Platform.isLinux || io.Platform.isMacOS;
    if (isDesktop) {
      await io.File(savedPath).writeAsBytes(bytes, flush: true);
    }
  }

  static void _openInFileManager(BuildContext context, ArchiveKey k) {
    final client = DeviceScope.clientOf(context);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            FileManagerPage(client: client, initialPath: _parent(k.remotePath)),
      ),
    );
  }

  static void _openOnMap(BuildContext context, ArchiveKey k) {
    final path = k.localPath;
    if (path == null || path.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FlipperMapPage(
          client: DeviceScope.clientOf(context),
          positions: PositionFeedScope.of(context),
          focusPinPath: path,
        ),
      ),
    );
  }

  static void _pickLocation(BuildContext context, ArchiveKey k) {
    final path = k.localPath;
    if (path == null || path.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FlipperMapPage(
          client: DeviceScope.clientOf(context),
          positions: PositionFeedScope.of(context),
          pickLocationFor: MapPickTarget(
            localPath: path,
            remotePath: k.remotePath,
            displayName: k.name,
          ),
        ),
      ),
    );
  }

  static String _parent(String path) {
    final idx = path.lastIndexOf('/');
    if (idx <= 0) return '/';
    return path.substring(0, idx);
  }

  static Future<void> confirmAndDelete(
    BuildContext context,
    ArchiveController controller,
    List<ArchiveKey> keys, {
    required bool local,
    required bool remote,
    VoidCallback? onDone,
  }) async {
    if (keys.isEmpty) return;
    final colors = context.appColors;
    final where = local
        ? context.l10n.archiveWhereThisPhone
        : context.l10n.archiveWhereDevice;
    final title = keys.length == 1
        ? context.l10n.archiveDeleteOneFrom(keys.first.name, where)
        : context.l10n.archiveDeleteManyFrom(keys.length, where);
    final message = local
        ? context.l10n.archiveDeleteLocalBody
        : context.l10n.archiveDeleteRemoteBody;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.dialogBackground,
        title: Text(title, style: TextStyle(color: colors.dialogText)),
        content: Text(
          message,
          style: TextStyle(color: colors.dialogMuted, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.l10n.commonCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              context.l10n.commonDelete,
              style: TextStyle(color: colors.danger),
            ),
          ),
        ],
      ),
    );
    if (ok == true) {
      await controller.deleteKeys(keys, local: local, remote: remote);
      if (context.mounted) {
        reportArchiveFailure(
          context,
          controller.lastFailure,
          context.l10n.archiveDeleteFailed,
        );
      }
      onDone?.call();
    }
  }

  static Future<bool> _hasCoordinates(ArchiveKey k) async {
    final path = k.localPath;
    if (path == null || path.isEmpty) return false;
    try {
      final file = io.File(path);
      if (!await file.exists()) return false;
      final content = await file.readAsString();
      double? lat;
      double? lon;
      for (final raw in content.split('\n')) {
        final line = raw.trim();
        if (line.isEmpty) continue;
        final lower = line.toLowerCase();
        final colon = line.indexOf(':');
        if (colon < 0) continue;
        final value = line.substring(colon + 1).trim();
        if (lower.startsWith('latitude:') ||
            lower.startsWith('latitute:') ||
            lower.startsWith('lat:')) {
          lat = double.tryParse(value);
        } else if (lower.startsWith('longitude:') ||
            lower.startsWith('lon:') ||
            lower.startsWith('lng:')) {
          lon = double.tryParse(value);
        }
      }
      if (lat == null || lon == null) return false;
      return lat != 0 || lon != 0;
    } catch (_) {
      return false;
    }
  }
}
