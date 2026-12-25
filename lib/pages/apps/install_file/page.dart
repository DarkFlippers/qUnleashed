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
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../theme/theme.dart';
import '../actions.dart';
import '../data/catalog_context.dart';
import '../data/install_engine.dart';
import 'folders.dart';

/// A `.fap` that is not from a catalog: what is in it, and a button that puts
/// it on the Flipper.
class InstallFilePage extends StatefulWidget {
  const InstallFilePage({
    super.key,
    required this.engine,
    required this.catalog,
    required this.fileName,
    required this.bytes,
  });

  final InstallEngine engine;

  /// Read for the firmware of the connected Flipper alone, which says whether
  /// the app will start there.
  final CatalogContext catalog;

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

  /// The Flipper [_folders] are of.
  DeviceToken? _asked;
  List<String>? _folders;
  String? _folder;

  /// The folder that already holds an app of this name.
  String? _current;
  bool _foldersFailed = false;
  bool _cancelled = false;
  String? _installedAt;

  FlipperClient get _client => widget.engine.client;
  bool get _installable => _info?.isValid ?? false;
  String get _alias => aliasFromFapPath(_fileName);
  String get _title => _info?.manifest?.name ?? _fileName;

  @override
  void initState() {
    super.initState();
    widget.engine.addListener(_changed);
    _link = _client.connectionStream.listen((_) => _onLink());
    _onLink();
  }

  @override
  void dispose() {
    widget.engine.removeListener(_changed);
    _link?.cancel();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Asks a Flipper that is new to this page where its apps are.
  void _onLink() {
    if (!mounted) return;
    final asked = _asked;
    if (asked != null && asked.isStale) {
      _asked = null;
      _folders = _folder = _current = _installedAt = null;
    }
    if (_client.isRpcReady && _asked == null && _installable) {
      _asked = _client.deviceToken;
      guarded('[InstallFile] reading the app folders', _readFolders);
    }
    setState(() {});
  }

  Future<void> _readFolders() async {
    final token = _asked = _client.deviceToken;
    setState(() => _foldersFailed = false);
    try {
      await widget.catalog.ensureDeviceFilters();
      final found = await findAppFolders(_client, _fileName);
      if (!mounted || token.isStale) return;
      setState(() {
        _folders = found.folders;
        _current = found.current;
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
    if (folder == null) return;
    final name = await nameForFlipper(context, _fileName);
    if (name == null || !mounted) return;
    setState(() => _fileName = name);
    if (_current == folder) {
      final replace = await QConfirmDialog.show(
        context,
        title: context.l10n.installFileReplaceTitle,
        message: context.l10n.installFileReplace(folder),
        confirmLabel: context.l10n.fmConflictReplace,
      );
      if (!replace || !mounted) return;
    }
    _cancelled = false;
    final path = '$kAppsRoot/$folder/$name';
    final ok = await widget.engine.installFile(
      fapPath: path,
      fapBytes: widget.bytes,
    );
    if (!mounted) return;
    if (ok) {
      setState(() {
        _installedAt = path;
        _current = folder;
      });
    } else if (!_cancelled) {
      context.showNotification(
        context.l10n.installFileFailed,
        type: QNotificationType.error,
      );
    }
  }

  void _cancel() {
    _cancelled = true;
    widget.engine.cancel(_alias);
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
                    deviceApi: widget.catalog.deviceApi,
                    deviceTarget: widget.catalog.deviceTarget,
                  ),
                ],
              ),
            ),
            if (_installable)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: _footer(colors),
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
      final cancelling = widget.engine.isCancelling(_alias);
      final sending = action.stage == AppActionStage.upload && !cancelling;
      return ProgressButton(
        text: cancelling
            ? strings.appActionCancel
            : switch (action.stage) {
                AppActionStage.queued => strings.appActionQueued,
                AppActionStage.check => strings.appActionCheck,
                _ => strings.appActionUpload,
              },
        color: colors.accent,
        onPressed: cancelling ? null : _cancel,
        progress: sending ? action.progress : null,
        indeterminate: !sending,
        showPercent: sending,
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
          onPressed: folders == null ? null : _install,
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
        text: button.toUpperCase(),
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
