import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../components/codec/fap/api_version.dart';
import '../../../components/codec/fap/icon.dart';
import '../../../components/filelist/columns.dart';
import '../../../components/filelist/empty_view.dart';
import '../../../components/filelist/sync_progress_bar.dart';
import '../../../components/filelist/toolbar.dart';
import '../../../components/codec/fap/info.dart';
import '../../../components/fap_facts.dart';
import '../../../components/icon.dart';
import '../../../theme/theme.dart';
import '../actions.dart';
import '../data/apps_backend.dart';
import '../data/atp/atp_index.dart';
import '../data/atp/atp_source.dart';
import '../data/catalog_mode.dart';
import '../data/catalog_state.dart';
import '../data/install_engine.dart';
import '../data/models/card.dart';
import '../data/version_step.dart';
import 'widgets/app_action.dart';
import 'widgets/apps_table.dart';

enum PackAction { install, update, downgrade, none }

class AtpInstallPage extends StatefulWidget {
  const AtpInstallPage({
    super.key,
    this.onOpenCatalog,
    this.onOpenManager,
    this.backend,
  });

  /// Null is [AppsBackend.instance]; a test brings its own.
  final AppsBackend? backend;

  final VoidCallback? onOpenCatalog;
  final VoidCallback? onOpenManager;

  @override
  State<AtpInstallPage> createState() => _AtpInstallPageState();
}

class _AtpInstallPageState extends State<AtpInstallPage> {
  late final AppsBackend _backend = widget.backend ?? AppsBackend.instance;
  final TextEditingController _searchCtrl = TextEditingController();
  final AppsSortState _sort = AppsSortState();

  String _query = '';
  String? _categoryFilter;
  AppsStatus? _status;

  AtpSource get _atp => _backend.atp;
  InstallEngine get _engine => _backend.engine;

  @override
  void initState() {
    super.initState();
    _backend.mode.addListener(_lookUpStatus);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(guarded('[AppsInstall] first load', _prime)),
    );
  }

  Future<void> _prime() async {
    // Together, so that a slow answer about the pack does not hold up what is on
    // the Flipper.
    await Future.wait([_backend.ensureIndex(), _backend.device.prime()]);
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    await _atp.downloadLatest();
    await _backend.manifests.refresh(force: true);
  }

  @override
  void dispose() {
    _backend.mode.removeListener(_lookUpStatus);
    _searchCtrl.dispose();
    super.dispose();
  }

  /// Whether an app from the pack may miss something in this firmware, or not
  /// load at all. Said once, for the whole pack.
  bool get _packUnusable {
    final device = parseApi(_backend.deviceApi);
    final pack = parseApi(_atp.block?.api);
    if (device == null || pack == null) return false;
    return apiFit(pack, device) < 2;
  }

  List<String> get _folders {
    final names = <String>{
      for (final entry in _atp.entries)
        if (entry.folder.isNotEmpty) entry.folder,
    }.toList()..sort();
    return names;
  }

  List<AtpEntry> _visible() {
    final query = _query.toLowerCase();
    final out = [
      for (final entry in _atp.entries)
        if (_categoryFilter == null || entry.folder == _categoryFilter)
          if (query.isEmpty ||
              entry.displayName.toLowerCase().contains(query) ||
              entry.appId.toLowerCase().contains(query) ||
              entry.folder.toLowerCase().contains(query))
            if (_status == null || _actionFor(entry) == PackAction.update)
              entry,
    ];
    out.sort((a, b) => _sort.compare(_facts(a), _facts(b)));
    return out;
  }

  AppsRowFacts _facts(AtpEntry entry) => (
    name: entry.displayName,
    folder: entry.folder,
    size: entry.size,
    version: entry.version,
  );

  void _onSort(String key) => setState(() => _sort.select(key));

  void _onStatus(AppsStatus? status) {
    setState(() => _status = status);
    _lookUpStatus();
  }

  bool get _statusKnown => _status == null || _backend.manifests.loaded;

  /// Finds out which apps [_status] fits: when it is chosen, and when a Flipper
  /// connects while it is. The mode settles after each connection, and until it
  /// has, the firmware and the catalogue to ask are not known.
  void _lookUpStatus() {
    if (_statusKnown || !_backend.isReady) return;
    if (_backend.mode.value == CatalogMode.resolving) return;
    unawaited(guarded('[AppsInstall] look up a status', _prime));
  }

  CatalogAppState _stateFor(AppCard card) => catalogAppState(
    card: card,
    manifest: _backend.manifests.byAlias(card.alias),
    targetSdk: _backend.targetSdk,
  );

  String? _installedVersion(AtpEntry entry) =>
      _backend.device.infoFor(entry.appId)?.manifest?.version;

  /// What installing this entry would do to the app already on the device: the
  /// pack can carry a newer build, the same one, or an older one — the last is
  /// still installable, it just walks the version back.
  PackAction _actionFor(AtpEntry entry) {
    if (_backend.manifests.byAlias(entry.appId) == null) {
      return PackAction.install;
    }
    final installed = parseApi(_installedVersion(entry));
    final pack = parseApi(entry.version);
    if (installed != null && pack != null) {
      final cmp = compareApi(pack, installed);
      if (cmp > 0) return PackAction.update;
      if (cmp < 0) return PackAction.downgrade;
    }
    final card = AppCard.fromAtp(entry, api: _atp.block?.api ?? '');
    return _stateFor(card) == CatalogAppState.update
        ? PackAction.update
        : PackAction.none;
  }

  Future<FapInfo?> _readFap(AtpEntry entry) async {
    try {
      final file = await AtpArchive.instance.fapFile(entry, _atp.tag);
      if (file == null || !await file.exists()) return null;
      return FapInfo.parse(await file.readAsBytes());
    } catch (_) {
      return null;
    }
  }

  /// Entries whose action sheet is being prepared, or is open.
  ///
  /// The sheet cannot be shown until the `.fap` has been read off disk and
  /// parsed, and the row stays tappable for as long as that takes - so two taps
  /// read the file twice and stacked two identical sheets, each to be dismissed
  /// separately. The release waits for the sheet to close, because showing it
  /// is awaited; that is wider than the bug needs and costs nothing, since a
  /// modal sheet already covers the row. Keyed on the entry, because preparing
  /// a sheet for a different app meanwhile is no worse than preparing the first
  /// one. #244.
  final Set<String> _preparingSheet = {};

  Future<void> _showActions(AtpEntry entry) async {
    if (!_preparingSheet.add(entry.appId)) return;
    try {
      await _showActionsFor(entry);
    } finally {
      // Not in setState: no row is drawn from this. Cleared even once the page
      // has gone, so an entry left in the set cannot wedge a later tap.
      _preparingSheet.remove(entry.appId);
    }
  }

  Future<void> _showActionsFor(AtpEntry entry) async {
    final colors = context.appColors;
    final card = AppCard.fromAtp(entry, api: _atp.block?.api ?? '');
    final action = _actionFor(entry);
    final busy = _engine.actions.containsKey(entry.appId);
    final fap = await _readFap(entry);
    if (!mounted) return;
    await AppActionSheet.show(
      context,
      icon: _EntryIcon(appId: entry.appId, size: 26, color: colors.accent),
      title: entry.displayName,
      subtitle: entry.installPath,
      details: FapFactsPanel(
        info: fap,
        checked: fap != null,
        showVerdict: false,
        pendingNote: context.l10n.appInstallToReadManifest,
      ),
      actions: (ctx) => [
        if (busy)
          AppActionEntry(
            label: ctx.l10n.commonCancel,
            icon: Icons.close,
            color: colors.danger,
            filled: true,
            onTap: () => _engine.cancel(entry.appId),
          )
        else if (action == PackAction.install)
          AppActionEntry(
            label: ctx.l10n.commonInstall,
            icon: Icons.download,
            color: colors.accent,
            filled: true,
            onTap: () => _engine.installOrUpdate(card),
          )
        else ...[
          if (action == PackAction.update)
            AppActionEntry(
              label: ctx.l10n.commonUpdate,
              icon: Icons.arrow_upward,
              color: colors.success,
              filled: true,
              onTap: () => _engine.installOrUpdate(card),
            )
          else if (action == PackAction.downgrade)
            AppActionEntry(
              label: ctx.l10n.appActionDowngrade,
              icon: Icons.arrow_downward,
              color: colors.danger,
              filled: true,
              onTap: () => _engine.installOrUpdate(card),
            ),
          AppActionEntry(
            label: ctx.l10n.commonOpen,
            icon: Icons.play_arrow_rounded,
            color: colors.accent,
            filled: action == PackAction.none,
            half: true,
            onTap: () => unawaited(
              guarded('[AppsInstall] launch', () => _launch(entry)),
            ),
          ),
          AppActionEntry(
            label: ctx.l10n.appActionUninstall,
            icon: Icons.delete_outline,
            color: colors.danger,
            half: true,
            onTap: () => unawaited(
              guarded(
                '[AppsInstall] uninstall',
                () => _engine.deleteInstalled(
                  alias: entry.appId,
                  fapPath: entry.installPath,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _launch(AtpEntry entry) {
    final path =
        _backend.manifests.byAlias(entry.appId)?.path ?? entry.installPath;
    return launchApp(context, () => _engine.launchPath(path), target: path);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final header = colors.accent;

    return AnimatedBuilder(
      animation: Listenable.merge([_atp, _engine, _backend.manifests]),
      builder: (context, _) {
        final visible = _visible();
        return Scaffold(
          backgroundColor: colors.background,
          appBar: AppBar(
            backgroundColor: header,
            foregroundColor: Colors.white,
            elevation: 0,
            scrolledUnderElevation: 0,
            surfaceTintColor: Colors.transparent,
            titleSpacing: 16,
            title: Row(
              children: [
                const Icon(Icons.extension, color: Colors.white, size: 18),
                const SizedBox(width: 8),
                const Text(
                  'All-the-plugins',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    _packUnusable
                        ? context.l10n.atpApiMismatch(
                            _atp.tag,
                            '${_atp.block?.api}',
                            '${_backend.deviceApi}',
                          )
                        : _atp.tag,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _packUnusable
                          ? colors.danger
                          : Colors.white.withValues(alpha: 0.5),
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.manage_search, color: Colors.white),
                tooltip: context.l10n.catalogManageTooltip,
                onPressed: widget.onOpenManager,
              ),
              IconButton(
                icon: const Icon(
                  Icons.storefront_outlined,
                  color: Colors.white,
                ),
                tooltip: context.l10n.atpCatalogTooltip,
                onPressed: widget.onOpenCatalog,
              ),
              CategorySyncButton(
                syncing: _atp.loading,
                enabled: !_atp.loading,
                catColor: header,
                onTap: () => unawaited(guarded('[AppsInstall] sync', _refresh)),
              ),
              CategoryCountBadge(
                filtered: visible.length,
                total: _atp.entries.length,
              ),
            ],
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(48),
              child: CategoryToolbar(
                searchCtrl: _searchCtrl,
                query: _query,
                filterVal: _categoryFilter,
                filterOpts: _folders,
                // No "not for this firmware" here: the pack is built for one
                // API, and the title says when that does not fit.
                status: appsStatusControl(
                  _status,
                  offered: const [AppsStatus.needsUpdate],
                  onChanged: _onStatus,
                ),
                sort: _sort.control(_onSort),
                catColor: header,
                colors: colors,
                showStar: false,
                onQueryChanged: (v) => setState(() => _query = v),
                onFilterChanged: (v) => setState(() => _categoryFilter = v),
              ),
            ),
          ),
          body: Column(
            children: [
              if (_atp.loading)
                SyncProgressBar(
                  icon: Icons.sync_rounded,
                  label: context.l10n.atpSyncingIndex,
                  progress: 0,
                  color: header,
                ),
              Expanded(child: _buildBody(visible, header)),
            ],
          ),
        );
      },
    );
  }

  /// What to say in place of an empty list when [_status] cannot be told for
  /// want of knowing what is on the Flipper, or null when that is known.
  String? _statusUnknown(BuildContext context) {
    if (_statusKnown) return null;
    if (!_backend.isReady) return context.l10n.managerConnectDevice;
    final busy =
        _backend.device.priming ||
        _backend.manifests.loading ||
        _backend.mode.value == CatalogMode.resolving;
    return busy
        ? context.l10n.appsChecking
        : context.l10n.appsUpdatesNotChecked;
  }

  Widget _buildBody(List<AtpEntry> visible, Color header) {
    if (_atp.entries.isEmpty) {
      // Three states, not two: reading it, read it and it was empty, and
      // could not read it at all. The third used to render as the second.
      // #112.
      final failed = !_atp.loading && _atp.failed;
      return ArchiveEmptyView(
        icon: failed ? Icons.cloud_off : Icons.extension_off,
        title: _atp.loading
            ? context.l10n.atpReadingRelease
            : failed
            ? context.l10n.appsLoadFailed
            : context.l10n.atpNoApps,
        subtitle: _atp.loading ? null : context.l10n.atpSyncToFetch,
      );
    }
    if (visible.isEmpty) {
      return ArchiveEmptyView(
        icon: Icons.search_off,
        title: _statusUnknown(context) ?? context.l10n.appsNothingMatches,
      );
    }

    return AppsTable<AtpEntry>(
      items: visible,
      sort: _sort,
      onSort: _onSort,
      header: header,
      // Returns the work rather than starting it. `RefreshIndicator` holds
      // its spinner until this future settles, and
      // `() async => unawaited(...)` settles immediately - so the spinner used
      // to vanish before the download had begun. `guarded` completes when the
      // task does and never rejects, which is also what the indicator wants.
      // #23
      onRefresh: () => guarded('[AppsInstall] pull to refresh', _refresh),
      rowBuilder: (entry, cols) => _EntryRow(
        key: ValueKey(entry.appId),
        entry: entry,
        cols: cols,
        header: header,
        packAction: _actionFor(entry),
        installed: _installedVersion(entry),
        action: _engine.actions[entry.appId],
        onTap: () => unawaited(
          guarded('[AppsInstall] open actions', () => _showActions(entry)),
        ),
      ),
    );
  }
}

class _EntryIcon extends StatelessWidget {
  const _EntryIcon({
    required this.appId,
    required this.size,
    required this.color,
  });

  final String appId;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final bits = AtpSource.instance.iconFor(appId);
    if (bits == null) {
      return Icon(Icons.extension_outlined, size: size, color: color);
    }
    return QIcon.xbm(
      bytes: bits,
      width: fapIconWidth,
      height: fapIconHeight,
      cacheKey: 'atp:$appId',
      color: color,
      size: size,
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    super.key,
    required this.entry,
    required this.cols,
    required this.header,
    required this.packAction,
    required this.installed,
    required this.action,
    required this.onTap,
  });

  final AtpEntry entry;
  final List<SizedColumn> cols;
  final Color header;
  final PackAction packAction;

  /// The version on the Flipper, or null when it is not known.
  final String? installed;
  final AppAction? action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AppsTableRow(
      cols: cols,
      header: header,
      progress: action?.progress,
      onTap: onTap,
      cell: _cell,
    );
  }

  Widget _cell(BuildContext context, ArchiveCol col) {
    final colors = context.appColors;
    // Of a version that installing would change.
    final highlight = switch (packAction) {
      PackAction.update => colors.success,
      PackAction.downgrade => colors.danger,
      _ => null,
    };
    final version = highlight == null
        ? entry.version
        : versionStep(installed, entry.version);
    switch (col.sortKey) {
      case 'size':
        return AppsSizeCell(bytes: entry.size);
      case 'version':
        return Align(
          alignment: Alignment.centerRight,
          child: AppsVersionText(version, highlight: highlight),
        );
      case 'folder':
        return AppsFolderCell(folder: entry.folder);
      default:
        final state = packAction == PackAction.install
            ? entry.appId
            : context.l10n.appIdInstalled(entry.appId);
        return AppsNameCell(
          header: header,
          icon: (foreground) =>
              _EntryIcon(appId: entry.appId, size: 16, color: foreground),
          title: entry.displayName,
          subtitle: subtitleWithVersion(
            cols,
            state,
            change: highlight == null ? null : version,
          ),
        );
    }
  }
}
