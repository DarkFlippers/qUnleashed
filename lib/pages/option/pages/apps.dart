import 'dart:async';

import 'package:dartufbt/dartufbt.dart';
import 'package:flutter/material.dart';

import '../../../components/cardlist.dart';
import '../../../components/codec/fap/api_version.dart';
import '../../../components/dialogs/choice.dart';
import '../../../components/navigation.dart';
import '../../../services/assembler/controller.dart';
import '../../../services/assembler/remote_build_service.dart';
import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
import '../../apps/data/apps_backend.dart';
import '../../apps/data/catalog_mode.dart';
import '../../apps/data/catalog_server.dart';

/// Settings -> Apps: the catalog and Flibler, which builds apps from source.
///
/// Follows the Android settings guidelines and Material 3:
/// - a row is a title with the setting's current status under it
///   (source.android.com/docs/core/settings/settings-guidelines);
/// - a single choice is a radio list in a dialog on a phone; on a desktop,
///   where a dialog only gets in the way, the radios sit in the card under
///   the setting's title;
/// - a free value such as a domain is a field under the last radio, as the
///   Private DNS hostname in Android;
/// - an action is an icon button at the end of the row it affects, in the
///   theme colour (M3 lists allow "text, icons, or icon buttons" there);
/// - the column keeps a max width instead of stretching (Android settings
///   pattern, "Adaptive layout").
class AppsSettingsPage extends StatefulWidget {
  const AppsSettingsPage({
    super.key,
    this.fromConsole = false,
    this.focusBuild = false,
    this.buildRemote,
  });

  /// Set when the Flibler console opened the page, so a job started here goes
  /// back to it instead of stacking a second console on top.
  final bool fromConsole;

  /// Scrolls to the Flibler groups, for the pages that open the build
  /// settings rather than the catalog ones.
  final bool focusBuild;

  /// Injectable for tests; the app always uses the configured singleton.
  @visibleForTesting
  final RemoteBuildService? buildRemote;

  @override
  State<AppsSettingsPage> createState() => _AppsSettingsPageState();
}

// ---------------------------------------------------------------------------
// Rows, actions and choices
// ---------------------------------------------------------------------------

const EdgeInsets _kRowPadding = EdgeInsets.fromLTRB(16, 12, 16, 12);
const double _kRowMinContentHeight = 48;
const double _kGroupSpacing = 16;

/// How wide the settings column grows.
const double _kMaxContentWidth = 720;

/// Desktop platforms pick from radios in the list, the others from a dialog:
/// the split is the input, not the window width, which on a desktop is
/// often narrow.
bool _isDesktop(BuildContext context) => switch (Theme.of(context).platform) {
  TargetPlatform.macOS ||
  TargetPlatform.windows ||
  TargetPlatform.linux => true,
  _ => false,
};

class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.title,
    this.value,
    this.valueColor,
    this.valueMaxLines = 2,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String? value;
  final Color? valueColor;
  final int valueMaxLines;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 16,
            height: 1.2,
            fontWeight: FontWeight.w500,
          ),
        ),
        if (value != null) ...[
          const SizedBox(height: 2),
          Text(
            value!,
            maxLines: valueMaxLines,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: valueColor ?? colors.textMuted,
              fontSize: 14,
              height: 1.2,
            ),
          ),
        ],
      ],
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _kRowMinContentHeight),
      child: Row(
        children: [
          Icon(icon, size: 24, color: colors.textSecondary),
          const SizedBox(width: 16),
          Expanded(child: text),
          if (trailing != null) ...[const SizedBox(width: 12), trailing!],
        ],
      ),
    );
  }
}

/// A row and what tapping it does: only a choice on a phone has a tap, the
/// other rows act through their own controls or not at all.
typedef _Entry = (Widget row, VoidCallback? onTap);

Widget _group(List<_Entry> entries, {String? title}) => GroupedCardList<_Entry>(
  title: title,
  cardPadding: _kRowPadding,
  items: entries,
  onTap: (entry) => entry.$2,
  itemBuilder: (_, entry) => entry.$1,
);

VoidCallback _run(String area, Future<void> Function() action) =>
    () => unawaited(guarded('[Settings/Apps] $area', action));

/// A Material 3 standard icon button in the theme colour: 24 dp icon, 40 dp
/// container, 48 dp target. While its work runs it shows a spinner, and
/// [onPressed] may then lead to where the work can be watched.
Widget _iconAction(
  BuildContext context, {
  required IconData icon,
  required String tooltip,
  required VoidCallback? onPressed,
  bool running = false,
}) => IconButton(
  tooltip: tooltip,
  onPressed: onPressed,
  color: context.appColors.accent,
  style: IconButton.styleFrom(
    iconSize: 24,
    minimumSize: const Size.square(40),
    tapTargetSize: MaterialTapTargetSize.padded,
  ),
  icon: running
      ? const SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        )
      : Icon(icon),
);

/// The settings choices of one group: on a phone the rows of one group
/// titled [title], on a desktop a group per choice.
List<Widget> _choiceGroups(
  BuildContext context,
  List<QChoiceSpec<Object?>> specs, {
  String? title,
}) => _isDesktop(context)
    ? [
        for (final spec in specs) ...[
          spec.desktopGroup(),
          const SizedBox(height: _kGroupSpacing),
        ],
      ]
    : [
        _group([
          for (final spec in specs)
            (
              _Row(
                icon: spec.icon,
                title: spec.title,
                value: spec.currentTitle,
              ),
              spec.openDialog(context),
            ),
        ], title: title),
        const SizedBox(height: _kGroupSpacing),
      ];

// ---------------------------------------------------------------------------
// Catalog
// ---------------------------------------------------------------------------

String _modeTitle(L10n s, CatalogModePreference value) => switch (value) {
  CatalogModePreference.auto => s.appsModeAuto,
  CatalogModePreference.catalog => s.appsModeCatalog,
  CatalogModePreference.sourceBuild => s.appsModeSourceBuild,
  CatalogModePreference.manager => s.appsModeManager,
};

String _modeSubtitle(L10n s, CatalogModePreference value) => switch (value) {
  CatalogModePreference.auto => s.appsModeAutoSubtitle,
  CatalogModePreference.catalog => s.appsModeCatalogSubtitle,
  CatalogModePreference.sourceBuild => s.appsModeSourceBuildSubtitle,
  CatalogModePreference.manager => s.appsModeManagerSubtitle,
};

String _serverName(L10n s, String server) => server == CatalogServer.official
    ? s.appsCatalogOfficial
    : Uri.parse(server).authority;

String? _parseDomain(String text) {
  try {
    return CatalogServer.normalize(text);
  } on FormatException {
    return null;
  }
}

/// By number, not text: as strings 87.10 sorted below 87.9.
int _newestFirst(String a, String b) {
  final pa = parseApi(a), pb = parseApi(b);
  if (pa == null || pb == null) return b.compareTo(a);
  return compareApi(pb, pa);
}

class _AppsSettingsPageState extends State<AppsSettingsPage> {
  final AppsBackend _backend = AppsBackend.instance;
  final _buildKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (widget.focusBuild) _scrollToBuild();
      await _backend.loadPreference();
      if (mounted) setState(() {});
      // The page can be the first screen that asks, so the mode is resolved
      // here too instead of waiting for the catalog to be opened.
      unawaited(guarded('[Settings/Apps] resolve mode', _backend.resolveMode));
    });
  }

  void _scrollToBuild() {
    final target = _buildKey.currentContext;
    if (target != null) Scrollable.ensureVisible(target);
  }

  Future<void> _applyServer(QChoice<String> choice) async {
    final value = choice.text ?? choice.value;
    if (value == _backend.api.server) return;
    await _applyPending(_backend.setServer(value));
  }

  Future<void> _applyProtocol(QChoice<CatalogProtocol> choice) async {
    if (choice.value == _backend.api.protocol) return;
    await _applyPending(_backend.setProtocol(choice.value));
  }

  /// Shows the change as started, then again once it has settled.
  Future<void> _applyPending(Future<void> pending) async {
    if (mounted) setState(() {});
    await pending;
    if (mounted) setState(() {});
  }

  Future<void> _applyMode(QChoice<CatalogModePreference> choice) async {
    if (choice.value == _backend.preference) return;
    await _backend.setPreference(choice.value);
    if (mounted) setState(() {});
  }

  Future<void> _recheck() async {
    await _backend.resolveMode(force: true);
    if (mounted) setState(() {});
  }

  /// The API versions the catalog serves for this device's target, newest
  /// first, with the one the app requests apps for marked.
  String _apis(L10n s) {
    if (_backend.catalogOffline) return s.appsStatusNoAnswer;
    final target = _backend.deviceTarget;
    final apis = {
      for (final sdk in _backend.serverSdks)
        if (target == null || sdk.target == target) sdk.api,
    }.toList()..sort(_newestFirst);
    if (apis.isEmpty) return s.appsStatusNone;
    final inUse = _backend.api.api;
    return [for (final api in apis) api == inUse ? s.appsApiInUse(api) : api]
        .join(', ');
  }

  List<QChoiceSpec<Object?>> _catalog(L10n s) {
    final server = _backend.api.server;
    const customServer = '';
    final known = [CatalogServer.official, ...CatalogServer.community];
    final isKnown = known.contains(server);
    return [
      QChoiceSpec<String>(
        icon: Icons.dns_outlined,
        title: s.appsCatalogServer,
        current: isKnown ? server : customServer,
        options: [
          for (final value in known)
            QChoiceOption(
              value,
              _serverName(s, value),
              subtitle: value == CatalogServer.official
                  ? Uri.parse(value).host
                  : null,
            ),
        ],
        custom: QChoiceCustom(
          value: customServer,
          label: s.appsCatalogCustom,
          display: _serverName(s, server),
          text: isKnown ? '' : server,
          hint: 'catalog.example.org',
          parse: _parseDomain,
          invalid: s.appsCatalogInvalidDomain,
        ),
        what: '[Settings/Apps] pick catalog',
        apply: _applyServer,
      ),
      QChoiceSpec<CatalogProtocol>(
        icon: Icons.swap_horiz,
        title: s.appsCatalogProtocol,
        current: _backend.api.protocol,
        options: [
          QChoiceOption(
            CatalogProtocol.v1,
            s.appsProtocolV1,
            subtitle: s.appsProtocolV1Subtitle,
          ),
          QChoiceOption(
            CatalogProtocol.v0,
            s.appsProtocolV0,
            subtitle: s.appsProtocolV0Subtitle,
          ),
        ],
        // Official has v0 only.
        enabled: server != CatalogServer.official,
        what: '[Settings/Apps] pick catalog protocol',
        apply: _applyProtocol,
      ),
      QChoiceSpec<CatalogModePreference>(
        icon: Icons.tune,
        title: s.appsGroupCatalogMode,
        current: _backend.preference,
        options: [
          for (final value in CatalogModePreference.values)
            QChoiceOption(
              value,
              _modeTitle(s, value),
              subtitle: _modeSubtitle(s, value),
            ),
        ],
        what: '[Settings/Apps] pick catalog mode',
        apply: _applyMode,
      ),
    ];
  }

  List<_Entry> _status(L10n s) {
    final colors = context.appColors;
    final resolving = _backend.mode.value == CatalogMode.resolving;
    return [
      (
        _Row(
          icon: Icons.memory,
          title: s.appsStatusFirmware,
          value: _backend.deviceApi == null
              ? s.appsStatusNotConnected
              : '${_backend.deviceApi} · ${_backend.deviceTarget}',
          valueColor: _backend.deviceApi != null ? colors.success : null,
        ),
        null,
      ),
      (
        _Row(
          icon: Icons.layers_outlined,
          title: s.appsCatalogApis,
          value: _apis(s),
          valueColor: _backend.catalogOffline ? colors.danger : null,
          trailing: _iconAction(
            context,
            icon: Icons.refresh,
            tooltip: resolving ? s.appsChecking : s.appsRecheck,
            running: resolving,
            onPressed: resolving ? null : _run('recheck mode', _recheck),
          ),
        ),
        null,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return AnimatedBuilder(
      animation: _backend.mode,
      builder: (context, _) {
        final s = context.l10n;
        return Scaffold(
          backgroundColor: colors.background,
          appBar: AppBar(
            title: Text(s.settingsAppsTitle),
            backgroundColor: colors.background,
            surfaceTintColor: colors.transparent,
          ),
          // Not a ListView: a lazy list does not build the Flibler groups
          // until they scroll in, so focusBuild would have nothing to reach.
          body: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _kMaxContentWidth),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ..._choiceGroups(context, _catalog(s)),
                    _group(_status(s), title: s.appsGroupStatus),
                    const SizedBox(height: _kGroupSpacing),
                    _FliblerSection(
                      key: _buildKey,
                      fromConsole: widget.fromConsole,
                      remote: widget.buildRemote,
                    ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Flibler
// ---------------------------------------------------------------------------

String _channelTitle(L10n s, UfbtUpdateChannel channel) => switch (channel) {
  UfbtUpdateChannel.release => s.fliblerChannelRelease,
  UfbtUpdateChannel.rc => s.fliblerChannelRc,
  UfbtUpdateChannel.dev => s.fliblerChannelDev,
};

String _channelSubtitle(L10n s, UfbtUpdateChannel channel) => switch (channel) {
  UfbtUpdateChannel.release => s.fliblerChannelReleaseSubtitle,
  UfbtUpdateChannel.rc => s.fliblerChannelRcSubtitle,
  UfbtUpdateChannel.dev => s.fliblerChannelDevSubtitle,
};

String _sourceTitle(L10n s, AssemblerSdkSource source) => switch (source) {
  AssemblerSdkSource.unleashed => 'Unleashed',
  AssemblerSdkSource.official => 'Official',
  AssemblerSdkSource.custom => s.fliblerSourceCustom,
};

String _backendTitle(L10n s, AssemblerBackendPreference preference) =>
    switch (preference) {
      AssemblerBackendPreference.auto => s.fliblerBackendAuto,
      AssemblerBackendPreference.server => s.fliblerBackendServer,
    };

String _backendSubtitle(L10n s, AssemblerBackendPreference preference) =>
    switch (preference) {
      AssemblerBackendPreference.auto => s.fliblerBackendAutoSubtitle,
      AssemblerBackendPreference.server => s.fliblerBackendServerSubtitle,
    };

/// An http(s) link with a host, the only kind the SDK index can be read from.
String? _parseIndexUrl(String text) {
  final uri = Uri.tryParse(text);
  if (uri == null || uri.host.isEmpty) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  return text;
}

/// Where builds run, the SDK this computer uses and the build server.
class _FliblerSection extends StatefulWidget {
  const _FliblerSection({super.key, required this.fromConsole, this.remote});

  final bool fromConsole;
  final RemoteBuildService? remote;

  @override
  State<_FliblerSection> createState() => _FliblerSectionState();
}

class _FliblerSectionState extends State<_FliblerSection> {
  final AssemblerController _ctrl = AssemblerController.instance;

  RemoteBuildService get _remote =>
      widget.remote ?? RemoteBuildService.instance;
  RemoteServerStatus? _serverStatus;
  String? _serverError;
  bool _serverLoading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ctrl.refreshStatus();
      unawaited(guarded('[Settings/Flibler] server status', _loadServerStatus));
    });
  }

  Future<void> _loadServerStatus() async {
    if (_serverLoading || !mounted) return;
    setState(() {
      _serverLoading = true;
      _serverError = null;
    });
    RemoteServerStatus? status;
    String? error;
    try {
      status = await _remote.serverStatus();
    } catch (e) {
      error = '$e';
    }
    if (!mounted) return;
    setState(() {
      _serverStatus = status;
      _serverError = error;
      _serverLoading = false;
    });
  }

  void _showConsole() {
    final navigator = Navigator.of(context);
    if (widget.fromConsole) {
      if (navigator.canPop()) navigator.pop();
      return;
    }
    openRoute(context, AppRoute.assemblerConsole);
  }

  Future<void> _applyBackend(QChoice<AssemblerBackendPreference> c) async {
    await _ctrl.setPreference(c.value);
    if (_ctrl.usesServerBuild && _serverStatus == null) {
      unawaited(guarded('[Settings/Flibler] server status', _loadServerStatus));
    }
  }

  Future<void> _applyChannel(QChoice<UfbtUpdateChannel> c) async =>
      _ctrl.setChannel(c.value);

  Future<void> _applySource(QChoice<AssemblerSdkSource> c) async {
    // The link first, so the custom source never reads an empty one.
    final url = c.text;
    if (url != null) await _ctrl.setCustomIndexUrl(url);
    await _ctrl.setSdkSource(c.value);
  }

  Future<void> _downloadSdk() async {
    _showConsole();
    await _ctrl.downloadSdk();
  }

  Future<void> _downloadToolchain() async {
    final upToDate = _ctrl.status?.toolchain.isUpToDate ?? false;
    _showConsole();
    await _ctrl.downloadToolchain(force: upToDate);
  }

  List<QChoiceSpec<Object?>> _settings(L10n s, bool supported, bool busy) => [
    QChoiceSpec<AssemblerBackendPreference>(
      icon: Icons.construction_outlined,
      title: s.fliblerGroupBuildWith,
      current: _ctrl.preference,
      options: [
        for (final value in AssemblerBackendPreference.values)
          QChoiceOption(
            value,
            _backendTitle(s, value),
            subtitle: _backendSubtitle(s, value),
          ),
      ],
      what: '[Settings/Apps] pick build backend',
      apply: _applyBackend,
      enabled: !busy,
    ),
    // The local controls stay on desktop whatever the resolved backend is:
    // this is the only place the SDK can be downloaded, and until it is,
    // builds keep going to the server.
    if (supported) ...[
      QChoiceSpec<UfbtUpdateChannel>(
        icon: Icons.alt_route,
        title: s.fliblerGroupSdkChannel,
        current: _ctrl.channel,
        options: [
          for (final value in const [
            UfbtUpdateChannel.release,
            UfbtUpdateChannel.dev,
          ])
            QChoiceOption(
              value,
              _channelTitle(s, value),
              subtitle: _channelSubtitle(s, value),
            ),
        ],
        what: '[Settings/Apps] pick SDK channel',
        apply: _applyChannel,
        enabled: !busy,
      ),
      QChoiceSpec<AssemblerSdkSource>(
        icon: Icons.source_outlined,
        title: s.fliblerGroupSdkIndex,
        current: _ctrl.sdkSource,
        options: [
          for (final value in AssemblerSdkSource.values)
            if (value.url != null)
              QChoiceOption(value, _sourceTitle(s, value), subtitle: value.url),
        ],
        custom: QChoiceCustom(
          value: AssemblerSdkSource.custom,
          label: s.fliblerCustomIndexTitle,
          display: _ctrl.customIndexUrl.isEmpty
              ? s.fliblerSetIndexUrl
              : _ctrl.customIndexUrl,
          text: _ctrl.customIndexUrl,
          hint: 'https://server/directory.json',
          parse: _parseIndexUrl,
          invalid: s.fliblerInvalidIndexUrl,
        ),
        what: '[Settings/Apps] pick SDK index',
        apply: _applySource,
        enabled: !busy,
      ),
    ],
  ];

  List<_Entry> _thisComputer(L10n s) {
    final colors = context.appColors;
    final status = _ctrl.status;
    if (status == null) {
      return [
        (
          _Row(
            icon: Icons.info_outline,
            title: s.fliblerStatusState,
            value: s.fliblerNotCheckedYet,
          ),
          null,
        ),
      ];
    }
    final toolchain = status.toolchain;
    final channel = _channelTitle(s, _ctrl.channel).toLowerCase();
    final sdkRunning = _ctrl.job == AssemblerJob.sdk;
    final toolchainRunning = _ctrl.job == AssemblerJob.toolchain;

    // While a download runs, its button shows the spinner and leads to the
    // console the download writes to.
    Widget download({
      required bool running,
      required IconData icon,
      required String label,
      required String detail,
      required Future<void> Function() action,
      required String area,
    }) => _iconAction(
      context,
      icon: icon,
      tooltip: running ? s.fliblerConsoleTab : '$label · $detail',
      running: running,
      onPressed: switch ((running, _ctrl.busy)) {
        (true, _) => _showConsole,
        (false, true) => null,
        (false, false) => _run(area, action),
      },
    );

    return [
      (
        _Row(
          icon: Icons.inventory_2_outlined,
          title: 'SDK',
          value: status.sdkDeployed
              ? '${status.version ?? '—'} · ${status.target ?? '—'}'
              : s.fliblerNotInstalled,
          valueColor: status.sdkDeployed ? colors.success : null,
          trailing: download(
            running: sdkRunning,
            icon: status.sdkDeployed ? Icons.sync : Icons.download,
            label: status.sdkDeployed
                ? s.fliblerUpdateSdk
                : s.fliblerDownloadSdk,
            detail: status.sdkDeployed
                ? s.fliblerSdkHave(status.version ?? '—', channel)
                : s.fliblerSdkSize(channel),
            action: _downloadSdk,
            area: 'download SDK',
          ),
        ),
        null,
      ),
      (
        _Row(
          icon: Icons.build_outlined,
          title: s.fliblerStatusToolchain,
          value: switch ((toolchain.isUpToDate, toolchain.isDeployed)) {
            (true, _) => 'v${toolchain.installedVersion}',
            (false, true) =>
              'v${toolchain.installedVersion} → v${toolchain.version}',
            (false, false) => s.fliblerNotInstalled,
          },
          valueColor: toolchain.isUpToDate ? colors.success : null,
          trailing: download(
            running: toolchainRunning,
            icon: switch ((toolchain.isUpToDate, toolchain.isDeployed)) {
              (true, _) => Icons.restart_alt,
              (false, true) => Icons.sync,
              (false, false) => Icons.download,
            },
            label: switch ((toolchain.isUpToDate, toolchain.isDeployed)) {
              (true, _) => s.fliblerReinstallToolchain,
              (false, true) => s.fliblerUpdateToolchain,
              (false, false) => s.fliblerDownloadToolchain,
            },
            detail: switch ((toolchain.isUpToDate, toolchain.isDeployed)) {
              (true, _) => s.fliblerToolchainReinstall(
                '${toolchain.installedVersion}',
              ),
              (false, true) => s.fliblerToolchainUpdate(
                '${toolchain.installedVersion}',
                toolchain.version,
              ),
              (false, false) => s.fliblerToolchainDownload(toolchain.version),
            },
            action: _downloadToolchain,
            area: 'download toolchain',
          ),
        ),
        null,
      ),
      (
        _Row(
          icon: Icons.folder_outlined,
          title: s.fliblerStatusStateDir,
          value: status.stateDir,
        ),
        null,
      ),
    ];
  }

  List<_Entry> _buildServer(L10n s) {
    final colors = context.appColors;
    final status = _serverStatus;
    final error = _serverError;
    return [
      (
        _Row(
          icon: Icons.link,
          title: s.fliblerStatusAddress,
          value: Uri.parse(_remote.serverUrl).host,
        ),
        null,
      ),
      if (!_remote.canBuild)
        (
          _Row(
            icon: Icons.key_outlined,
            title: s.fliblerStatusSigningKey,
            value: s.fliblerKeyMissing,
            valueColor: colors.danger,
          ),
          null,
        ),
      (
        _Row(
          icon: Icons.cloud_outlined,
          title: s.fliblerStatusServer,
          value: switch ((_serverLoading, error, status)) {
            (true, _, _) => s.fliblerChecking,
            (false, final error?, _) => '${s.fliblerUnreachable}\n$error',
            (false, null, final status?) => s.fliblerOnlineVersion(
              status.version,
            ),
            (false, null, null) => s.fliblerNotCheckedYet,
          },
          valueMaxLines: 3,
          valueColor: switch ((_serverLoading, error, status)) {
            (true, _, _) => null,
            (false, _?, _) => colors.danger,
            (false, null, _?) => colors.success,
            (false, null, null) => null,
          },
          trailing: _iconAction(
            context,
            icon: Icons.refresh,
            tooltip: _serverLoading ? s.fliblerChecking : s.fliblerCheckServer,
            running: _serverLoading,
            onPressed: _serverLoading
                ? null
                : _run('check build server', _loadServerStatus),
          ),
        ),
        null,
      ),
      (
        _Row(
          icon: Icons.inventory_2_outlined,
          title: s.fliblerStatusDeployedSdk,
          value: switch (status?.sdkVersions) {
            null => '—',
            [] => s.fliblerDeploysOnFirstBuild,
            final versions => versions.join(', '),
          },
        ),
        null,
      ),
      (
        _Row(
          icon: Icons.queue_outlined,
          title: s.fliblerStatusQueue,
          value: status == null
              ? '—'
              : s.fliblerQueueLength(status.queueLength),
        ),
        null,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _ctrl,
    builder: (context, _) {
      final s = context.l10n;
      final supported = AssemblerController.isSupported;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ..._choiceGroups(
            context,
            _settings(s, supported, _ctrl.busy),
            title: 'Flibler',
          ),
          // The choice groups end with their own spacing.
          if (supported) ...[
            _group(_thisComputer(s), title: s.fliblerGroupThisComputer),
            const SizedBox(height: _kGroupSpacing),
          ],
          _group(_buildServer(s), title: s.fliblerBackendServer),
        ],
      );
    },
  );
}
