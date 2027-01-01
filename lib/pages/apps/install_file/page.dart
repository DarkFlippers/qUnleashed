import 'dart:async';
import 'dart:typed_data';

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';

import '../../../components/appbar.dart';
import '../../../components/codec/fap/icon.dart';
import '../../../components/codec/fap/info.dart';
import '../../../components/dialogs/confirm.dart';
import '../../../components/dialogs/connection.dart';
import '../../../components/dialogs/name.dart';
import '../../../components/fap_facts.dart';
import '../../../components/icon.dart';
import '../../../components/notification.dart';
import '../../../components/progress_button.dart';
import '../../../components/sensitive_surface.dart';
import '../../../services/exists_on_flipper.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../theme/theme.dart';
import '../actions.dart';
import '../catalog/widgets/action_button.dart';
import '../data/catalog_context.dart';
import '../data/install_engine.dart';
import 'folders.dart';

/// A `.fap` that is not from a catalog: what is in it, and a button that puts
/// it on the Flipper.
class InstallFilePage extends StatefulWidget {
  const InstallFilePage({
    super.key,
    required this.engine,
    required this.fileName,
    required this.bytes,
  });

  final InstallEngine engine;

  /// With its `.fap`.
  final String fileName;
  final Uint8List bytes;

  @override
  State<InstallFilePage> createState() => _InstallFilePageState();
}

class _InstallFilePageState extends State<InstallFilePage> {
  late final FapInfo? _info = FapInfo.parse(widget.bytes);
  late final Uint8List? _icon = extractFapIcon(widget.bytes)?.icon;

  /// What it will be called on the Flipper. A browser that already has the
  /// file saves the next one as `snake (1).fap`, and installed under that name
  /// it would be a second app beside the first.
  late String _fileName = widget.fileName.replaceFirst(
    RegExp(r'\s*\(\d+\)(?=\.fap$)', caseSensitive: false),
    '',
  );

  StreamSubscription<FlipperConnectionState>? _link;

  /// The Flipper that [_folders] were read from.
  DeviceToken? _asked;
  List<String>? _folders;
  String? _folder;
  bool _foldersFailed = false;

  /// From the tap to the last word about it, which is longer than the engine
  /// has an action for it.
  bool _installing = false;

  /// How far the install was when the user cancelled it.
  AppActionStage? _cancelledAt;
  String? _installedAt;

  FlipperClient get _client => widget.engine.client;
  bool get _installable => _info?.isValid ?? false;
  String get _alias => aliasFromFapPath(_fileName);
  String get _title => _info?.manifest?.name ?? _fileName;

  @override
  void initState() {
    super.initState();
    _link = _client.connectionStream.listen((_) => _onLink());
    _onLink();
  }

  @override
  void dispose() {
    _link?.cancel();
    super.dispose();
  }

  /// Asks a Flipper that is new to this page where its apps are.
  void _onLink() {
    if (!mounted) return;
    final asked = _asked;
    if (asked != null && asked.isStale) {
      _asked = null;
      _folders = _folder = _installedAt = null;
    }
    if (_client.isRpcReady && _asked == null && _installable) {
      guarded('[InstallFile] reading the app folders', _readFolders);
    }
    setState(() {});
  }

  Future<void> _readFolders() async {
    final token = _asked = _client.deviceToken;
    setState(() => _foldersFailed = false);
    try {
      await widget.engine.catalog.ensureDeviceFilters();
      final found = await findAppFolders(_client, _fileName);
      if (!mounted || token.isStale) return;
      setState(() {
        _folders = found.folders;
        _folder ??= found.current ?? kDefaultAppFolder;
      });
    } catch (e) {
      // Kept, because the page only says that it could not.
      LogService.caught('[InstallFile] could not read the app folders: $e');
      if (mounted && token.isCurrent) setState(() => _foldersFailed = true);
    }
  }

  Future<void> _install() async {
    final folder = _folder;
    if (folder == null || _installing) return;
    final name = await nameForFlipper(context, _fileName);
    if (name == null || !mounted) return;
    setState(() {
      _fileName = name;
      _installing = true;
    });
    try {
      await _put(folder, '$kAppsRoot/$folder/$name');
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<void> _put(String folder, String path) async {
    final flipper = _client.deviceToken;
    // Asked now and of this very path: the name may be new, and the app may be
    // in more than one folder.
    final bool replaces;
    try {
      replaces = await existsOnFlipper(_client, path);
    } catch (e) {
      LogService.caught('[InstallFile] could not look for the app: $e');
      _fail(l10n.installFileFailed);
      return;
    }
    if (!mounted) return;
    if (replaces) {
      final agreed = await QConfirmDialog.show(
        context,
        title: context.l10n.installFileReplaceTitle,
        message: context.l10n.installFileReplace(folder),
        confirmLabel: context.l10n.fmConflictReplace,
      );
      if (!agreed || !mounted) return;
    }
    // Another Flipper by now, which was not asked.
    if (flipper.isStale) return;
    _cancelledAt = null;
    final ok = await widget.engine.installFile(
      fapPath: path,
      fapBytes: widget.bytes,
    );
    // And here the page is about that other one already.
    if (!mounted || flipper.isStale) return;
    if (ok) {
      setState(() => _installedAt = path);
    } else if (_cancelledAt == AppActionStage.queued) {
      // It had not started, so nothing on the Flipper changed.
    } else if (replaces) {
      // After a cancel too. The first bytes written empty the file that was
      // there, and a cancel deletes what is left of it.
      _fail(l10n.installFileReplaceFailed);
    } else if (_cancelledAt == null) {
      _fail(l10n.installFileFailed);
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    context.showNotification(message, type: QNotificationType.error);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: QPageAppBar(
        client: _client,
        title: _title,
        titleIsName: true,
        backgroundColor: colors.accent,
        foregroundColor: colors.onAccent,
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _header(colors),
                  const SizedBox(height: 16),
                  FapFactsPanel(
                    info: _info,
                    deviceApi: widget.engine.catalog.deviceApi,
                    deviceTarget: widget.engine.catalog.deviceTarget,
                  ),
                ],
              ),
            ),
            if (_installable)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: ListenableBuilder(
                  listenable: widget.engine,
                  builder: (context, _) => _footer(colors),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _header(QAppColors colors) => Row(
    children: [
      Container(
        width: 56,
        height: 56,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colors.accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
        ),
        child: _icon == null
            ? Icon(Icons.extension_outlined, color: colors.accent, size: 32)
            : QIcon.xbm(
                bytes: _icon,
                width: fapIconWidth,
                height: fapIconHeight,
                cacheKey: 'file:${identityHashCode(widget.bytes)}',
                color: colors.accent,
                size: 32,
              ),
      ),
      const SizedBox(width: 14),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SensitiveText(
              _title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            if (_title != _fileName)
              SensitiveText(
                _fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: colors.textMuted, fontSize: 12),
              ),
          ],
        ),
      ),
    ],
  );

  Widget _footer(QAppColors colors) {
    final strings = context.l10n;
    final action = widget.engine.actions[_alias];
    if (action != null) {
      return AppProgressButton(
        engine: widget.engine,
        action: action,
        onCancel: () => _cancelledAt = action.stage,
      );
    }
    if (_installing) {
      return ProgressButton(
        text: strings.appActionCheck,
        color: colors.accent,
        indeterminate: true,
      );
    }
    if (!_client.isRpcReady) {
      return _step(
        colors,
        strings.catalogConnectToInstall,
        strings.commonConnect,
        () => promptConnectDevice(context),
      );
    }
    if (_foldersFailed) {
      return _step(
        colors,
        strings.installFileFoldersFailed,
        strings.commonRetry,
        () => guarded('[InstallFile] reading the app folders', _readFolders),
      );
    }
    final installedAt = _installedAt;
    if (installedAt != null) {
      return _step(
        colors,
        strings.installFileDone(_folder ?? ''),
        strings.appActionOpen,
        () => launchApp(
          context,
          () => widget.engine.launchPath(installedAt),
          target: installedAt,
        ),
      );
    }
    final folders = _folders;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                strings.installFileFolder,
                style: TextStyle(color: colors.textSecondary, fontSize: 14),
              ),
            ),
            if (folders == null)
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  color: colors.accent,
                  strokeWidth: 2,
                ),
              )
            else
              _FolderMenu(
                folders: folders,
                folder: _folder!,
                onChosen: (folder) => setState(() => _folder = folder),
              ),
          ],
        ),
        const SizedBox(height: 12),
        ProgressButton(
          text: strings.appActionInstall,
          color: folders == null ? colors.textMuted : colors.accent,
          onPressed: folders == null
              ? null
              : () => guarded('[InstallFile] installing', _install),
        ),
      ],
    );
  }

  Widget _step(
    QAppColors colors,
    String says,
    String button,
    VoidCallback onPressed,
  ) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        says,
        textAlign: TextAlign.center,
        style: TextStyle(color: colors.textSecondary, fontSize: 14),
      ),
      const SizedBox(height: 12),
      ProgressButton(
        text: context.l10n.capitals(button),
        color: colors.accent,
        onPressed: onPressed,
      ),
    ],
  );
}

class _FolderMenu extends StatelessWidget {
  const _FolderMenu({
    required this.folders,
    required this.folder,
    required this.onChosen,
  });

  final List<String> folders;
  final String folder;
  final ValueChanged<String> onChosen;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return PopupMenuButton<String>(
      initialValue: folder,
      onSelected: onChosen,
      position: PopupMenuPosition.under,
      color: colors.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      itemBuilder: (context) => [
        for (final name in folders)
          PopupMenuItem<String>(
            value: name,
            child: SensitiveText(
              name,
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: name == folder ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SensitiveText(
              folder,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            Icon(Icons.arrow_drop_down, color: colors.textSecondary),
          ],
        ),
      ),
    );
  }
}
