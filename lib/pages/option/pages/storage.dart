import 'dart:async';
import 'dart:io' as io;

import 'package:dartufbt/dartufbt.dart';
import 'package:flutter/material.dart';

import '../../../components/fit_text.dart';
import '../../../components/cardlist.dart';
import '../../../components/format.dart';
import '../../../components/icon.dart';
import '../../../services/http/app_http.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../services/permissions/permission.dart';
import '../../../services/storage/paths.dart';
import '../../../services/storage/fap_icons.dart';
import '../../../theme/theme.dart';
import '../../../components/dialogs/storage_permission.dart';
import '../../../components/notification.dart';
import '../../../components/permission_notice.dart';
import '../../../components/storage_notice.dart';
import '../../../services/assembler/controller.dart';

class _StorageArea {
  const _StorageArea({
    required this.group,
    required this.title,
    required this.subtitle,
    required this.resolve,
    this.clear,
  });

  final String group;
  final String title;
  final String subtitle;
  final Future<io.Directory> Function() resolve;

  /// Set when clearing needs more than wiping the folder, as for the SDK that
  /// also has to reset the assembler status.
  final Future<void> Function()? clear;
}

const _groupFlibler = 'Flibler (ufbt)';

Future<void> _clearUfbtSdk() async {
  await clearDirectory(UfbtPaths.resolve().currentSdkDir);
  AssemblerController.instance.refreshStatus();
}

Future<void> _clearUfbtToolchain() async {
  await clearDirectory(UfbtPaths.resolve().toolchainDir);
  AssemblerController.instance.refreshStatus();
}

List<_StorageArea> _buildAreas(L10n s) => [
  _StorageArea(
    group: s.storageGroupAppFolders,
    title: s.storageDeviceData,
    subtitle: s.storageDeviceDataSubtitle,
    resolve: appDevicesDirectory,
  ),
  _StorageArea(
    group: s.storageGroupAppFolders,
    title: s.storageScreenshots,
    subtitle: s.storageScreenshotsSubtitle,
    resolve: appScreenshotsDirectory,
  ),
  _StorageArea(
    group: s.storageGroupAppFolders,
    title: s.storageRecordings,
    subtitle: s.storageRecordingsSubtitle,
    resolve: appRecordingsDirectory,
  ),
  _StorageArea(
    group: s.storageGroupAppFolders,
    title: s.storageAnimations,
    subtitle: s.storageAnimationsSubtitle,
    resolve: appAnimationsDirectory,
  ),
  _StorageArea(
    group: s.storageGroupAppFolders,
    title: s.storageIrLibrary,
    subtitle: s.storageIrLibrarySubtitle,
    resolve: irLibRepositoryDirectory,
  ),
  _StorageArea(
    group: s.storageGroupAppFolders,
    title: 'All-the-plugins',
    subtitle: s.storageAllThePluginsSubtitle,
    resolve: atpRepositoryDirectory,
  ),
  _StorageArea(
    group: s.storageGroupInternal,
    title: s.storageAppIconCache,
    subtitle: s.storageAppIconCacheSubtitle,
    resolve: fapIconRepoDirectory,
  ),
  _StorageArea(
    group: s.storageGroupInternal,
    title: s.storageNetworkCache,
    subtitle: s.storageNetworkCacheSubtitle,
    resolve: AppHttp.httpCacheDirectory,
  ),
  _StorageArea(
    group: s.storageGroupInternal,
    title: s.storageShareCache,
    subtitle: s.storageShareCacheSubtitle,
    resolve: shareCacheDirectory,
  ),
  if (AssemblerController.isSupported) ...[
    _StorageArea(
      group: _groupFlibler,
      title: s.storageFirmwareSdk,
      subtitle: s.storageFirmwareSdkSubtitle,
      resolve: () async => UfbtPaths.resolve().currentSdkDir,
      clear: _clearUfbtSdk,
    ),
    _StorageArea(
      group: _groupFlibler,
      title: s.storageArmToolchain,
      subtitle: s.storageArmToolchainSubtitle,
      resolve: () async => UfbtPaths.resolve().toolchainDir,
      clear: _clearUfbtToolchain,
    ),
  ],
];

List<String> _buildGroups(L10n s) => [
  s.storageGroupAppFolders,
  s.storageGroupInternal,
  if (AssemblerController.isSupported) _groupFlibler,
];

class StorageSettingsPage extends StatefulWidget {
  const StorageSettingsPage({super.key});

  @override
  State<StorageSettingsPage> createState() => _StorageSettingsPageState();
}

class _StorageSettingsPageState extends State<StorageSettingsPage> {
  final Map<int, int?> _sizes = {};
  final Set<int> _clearing = {};

  List<_StorageArea> get _areas => _buildAreas(l10n);

  @override
  void initState() {
    super.initState();
    _refreshSizes();
  }

  /// Re-sizes every area, and returns before any of them has finished.
  ///
  /// `void` and not `Future<void>`: it awaits nothing - the whole point is
  /// that the areas size concurrently - so a future here was one every caller
  /// could await for no effect, and `StorageRootNotice.onChanged` wanting a
  /// `VoidCallback` would have had to drop it with a bare `unawaited`.
  void _refreshSizes() {
    // Started rather than awaited so the areas size concurrently, which is the
    // point of the loop. _areas rebuilds the whole list on every read, so it
    // is read once rather than twice per iteration.
    final areas = _areas;
    for (var i = 0; i < areas.length; i++) {
      unawaited(_sizeArea(i, areas[i]));
    }
  }

  /// Sizes one area, and records a failure rather than dropping it.
  ///
  /// directorySize guards its own walk but opens with an exists() outside that
  /// guard, so a directory the OS refuses throws - and a future started and
  /// not awaited takes its failure to the zone. At error level, so it survives
  /// into a release build and reaches the reporting channel rather than
  /// const-folding away.
  ///
  /// The catch covers the sizing only. Around the setState as well it would
  /// swallow a build-phase error and report it as a failed directory.
  Future<void> _sizeArea(int index, _StorageArea area) async {
    final int size;
    try {
      size = await directorySize(await area.resolve());
    } catch (error, stack) {
      LogService.error(
        '[Storage] could not size ${area.title}: $error\n$stack',
      );
      return;
    }
    if (mounted) setState(() => _sizes[index] = size);
  }

  Future<void> _clearArea(int index) async {
    final area = _areas[index];
    final confirmed =
        await showDialog<bool>(
          context: context,
          barrierColor: context.appColors.dialogBarrier,
          builder: (ctx) => AlertDialog(
            title: Text(
              ctx.l10n.storageClearTitle(ctx.l10n.midSentence(area.title)),
            ),
            content: Text(ctx.l10n.storageClearBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(ctx.l10n.commonCancel),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(
                  ctx.l10n.commonClear,
                  style: TextStyle(color: ctx.appColors.danger),
                ),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    setState(() => _clearing.add(index));
    try {
      final clear = area.clear;
      if (clear != null) {
        await clear();
      } else {
        await clearDirectory(await area.resolve());
      }
      if (mounted) {
        context.showNotification(
          context.l10n.storageCleared(area.title),
          type: QNotificationType.good,
        );
      }
    } catch (e) {
      if (mounted) {
        context.showNotification(
          context.l10n.storageClearFailed('$e'),
          type: QNotificationType.error,
        );
      }
    } finally {
      if (mounted) setState(() => _clearing.remove(index));
      _refreshSizes();
    }
  }

  Widget _tile(BuildContext context, int index) {
    final colors = context.appColors;
    final area = _areas[index];
    final size = _sizes[index];
    final clearing = _clearing.contains(index);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                area.title,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                area.subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 12,
                  height: 1.2,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Text(
          size == null ? '…' : formatBytesScaled(size, topUnitPrecision: 2),
          style: TextStyle(color: colors.textSecondary, fontSize: 12),
        ),
        const SizedBox(width: 2),
        if (clearing)
          const Padding(
            padding: EdgeInsets.all(12),
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else
          IconButton(
            onPressed: (size ?? 0) > 0 ? () => _clearArea(index) : null,
            icon: QIcon(
              asset: 'assets/ic/action/trash.svg',
              color: (size ?? 0) > 0 ? colors.danger : colors.textMuted,
              size: 18,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: FitText.line(child: Text(context.l10n.settingsStorageTitle)),
        backgroundColor: colors.background,
        surfaceTintColor: colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 10),
        children: [
          // This page reported 0 B for every folder under a denied storage
          // permission: `directorySize` cannot walk what it may not list, and
          // the failure went to the log only. A user reading zeroes here has
          // every reason to think their keys and dumps are gone. #351.
          PermissionNotice(
            permission: AppPermission.storage,
            severity: PermissionNoticeSeverity.blocking,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            title: context.l10n.permissionStorageDeniedTitle,
            body: context.l10n.permissionStorageDeniedSizes,
            actionLabel: context.l10n.permissionStorageGrant,
            onAction: () => unawaited(promptStorageAccess(context)),
          ),
          // The other reason a folder is not where the user expects, and the
          // one this page is the only place to learn about: #514, where
          // Documents would not hold the app's folder at all and the files
          // went to the application support folder instead. The sizes below
          // are then correct and the paths are not the ones every other
          // sentence in the app names.
          //
          // Below the permission notice on purpose. On Android a refused
          // `MANAGE_EXTERNAL_STORAGE` is the cause and there is a button that
          // fixes it; this one draws nothing there, because the fallback is
          // desktop-only. Only one of the two can ever be on screen.
          StorageRootNotice(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            // The areas were sized against the old root, so every figure on
            // the page is about a folder the app no longer writes to.
            onChanged: _refreshSizes,
          ),
          for (final group in _buildGroups(context.l10n)) ...[
            GroupedCardList<int>(
              title: group,
              items: [
                for (var i = 0; i < _areas.length; i++)
                  if (_areas[i].group == group) i,
              ],
              itemBuilder: _tile,
            ),
            if (group != _buildGroups(context.l10n).last)
              const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }
}
