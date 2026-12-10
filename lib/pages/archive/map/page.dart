import '../../../services/guarded.dart';
import '../../../services/localization/l10n.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../../theme/theme.dart';
import '../../../components/notification.dart';
import 'controller.dart';
import 'data/settings.dart';
import 'pick_follow.dart';
import 'tile_http_client.dart';
import '../../../components/icon.dart';
import '../../../components/navigation.dart';
import '../../../components/archive/models/pin.dart';
import '../../../components/filelist/empty_view.dart';

part 'widgets/circle_button.dart';
part 'widgets/panel.dart';
part 'widgets/sheet.dart';

class FlipperMapPage extends StatefulWidget {
  const FlipperMapPage({
    super.key,
    required this.client,
    this.focusPinPath,
    this.pickLocationFor,
  });

  /// The Flipper a pin is read from and written back to. Required rather
  /// than defaulted, for the reason in [FileManagerPage]. ADR 0002.
  final FlipperClient client;

  final String? focusPinPath;
  final MapPickTarget? pickLocationFor;

  @override
  State<FlipperMapPage> createState() => _FlipperMapPageState();
}

enum _MapMode { browse, pick }

class _FlipperMapPageState extends State<FlipperMapPage> {
  late final MapToolController _controller;
  final MapSettings _settings = MapSettings.instance;
  final MapController _mapController = MapController();
  MapPin? _selectedPin;
  bool _initialCentered = false;
  bool _centeredOnPinsOnly = false;
  bool _userMovedMap = false;
  bool _initialPinSelected = false;
  bool _mapReady = false;
  bool _saving = false;
  String? _failedTemplate;
  Timer? _tileQuietTimer;
  int _tileFailures = 0;
  String? _noticeKey;
  QNotificationHandle? _notice;

  bool _panelOpen = true;

  // TileLayer builds a NetworkTileProvider — and with it a fresh HTTP client
  // and connection pool — inside its constructor. This page rebuilds on every
  // position fix, so a per-build provider meant no keep-alive at all and a new
  // TLS handshake per tile. One provider per tile source instead; the outgoing
  // TileLayer state disposes it when the source (and so the layer key) changes.
  String? _tileSource;
  NetworkTileProvider? _tileProvider;
  TileHttpClient? _tileClient;

  _MapMode _mode = _MapMode.browse;
  MapPickTarget? _pickTarget;
  late final bool _openedInPickMode;
  PickFollow _pickFollow = PickFollow(following: false);

  /// A location request the picker's button started is still running.
  bool _locating = false;

  @override
  void initState() {
    super.initState();
    _controller = MapToolController(client: widget.client)
      ..addListener(_onChanged);
    _settings.addListener(_onChanged);
    unawaited(guarded('[Map] load settings', _settings.load));
    _openedInPickMode = widget.pickLocationFor != null;
    if (_openedInPickMode) {
      _mode = _MapMode.pick;
      _pickTarget = widget.pickLocationFor;
      _pickFollow = PickFollow.forTarget(_pickTarget);
    }
    _controller.initialize();
  }

  @override
  void dispose() {
    _notice?.close();
    _tileQuietTimer?.cancel();
    // `NetworkTileProvider` closes only a client it created itself, and this
    // one is passed in, so without this the chain down to `HttpClient` and its
    // keep-alive sockets is simply abandoned. Safe here and nowhere earlier:
    // the layer has already aborted its pending tiles, and those arrive as
    // `RequestAbortedException` rather than as a failure to count.
    _tileClient?.close();
    _settings.removeListener(_onChanged);
    _controller.removeListener(_onChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    _maybeSelectInitialPin();
    setState(() {});
    _maybeAutoCenter();
    _maybeFollowUser();
  }

  void _maybeAutoCenter() {
    if (!_mapReady) return;
    if (_mode == _MapMode.pick) {
      // A pin's saved coordinates are where the map opened, or where
      // `_enterEditModeFor` moved it, so there is nothing to do for them
      // here; [PickFollow] decides the rest.
      final p = _controller.userPosition;
      final camera = _pickFollow.cameraFor(
        p == null ? null : LatLng(p.latitude, p.longitude),
        accuracyMeters: p?.accuracy,
      );
      if (camera != null) _mapController.move(camera.center, camera.zoom);
      return;
    }

    final selected = _selectedPin;
    if (selected != null) {
      if (_initialCentered) return;
      _initialCentered = true;
      _centeredOnPinsOnly = false;
      _mapController.move(LatLng(selected.latitude, selected.longitude), 17);
      return;
    }

    final p = _controller.userPosition;
    if (p != null) {
      // Pins are read from disk long before the first fix arrives, so the
      // fallback below normally claims the initial centring and the map never
      // moves to the user on its own. Treat that framing as provisional and
      // upgrade to the real position once it lands — unless the map has been
      // panned by hand in the meantime.
      if (_initialCentered && !(_centeredOnPinsOnly && !_userMovedMap)) return;
      _initialCentered = true;
      _centeredOnPinsOnly = false;
      _mapController.move(LatLng(p.latitude, p.longitude), 16);
      return;
    }

    if (_initialCentered) return;
    if (_controller.pins.isNotEmpty) {
      _initialCentered = true;
      _centeredOnPinsOnly = true;
      final first = _controller.pins.first;
      _mapController.move(LatLng(first.latitude, first.longitude), 14);
    }
  }

  void _maybeFollowUser() {
    if (!_settings.autoCenter ||
        !_mapReady ||
        _mode != _MapMode.browse ||
        !_initialCentered) {
      return;
    }
    final target = _activeTarget();
    if (target == null) return;
    _mapController.move(target, _mapController.camera.zoom);
  }

  LatLng? _activeTarget() {
    if (_settings.trackDevice) {
      final d = _controller.devicePosition;
      if (d != null && d.hasFix) return LatLng(d.latitude, d.longitude);
    }
    final p = _controller.userPosition;
    if (p == null) return null;
    return LatLng(p.latitude, p.longitude);
  }

  void _maybeSelectInitialPin() {
    final path = widget.focusPinPath;
    if (_initialPinSelected || path == null || path.isEmpty) return;
    for (final pin in _controller.pins) {
      if (pin.path == path || pin.id == path) {
        _selectedPin = pin;
        _initialPinSelected = true;
        break;
      }
    }
  }

  /// Following is one mode with two targets, not two switches: [MapSettings]
  /// stores "follow" in `autoCenter` and "the target is the Flipper" in
  /// `trackDevice`. So exactly one of the two buttons can read as active, and
  /// tapping the active one stops following altogether.
  bool get _followingMe => _settings.autoCenter && !_settings.trackDevice;

  bool get _followingDevice => _settings.autoCenter && _settings.trackDevice;

  void _stopFollowing() {
    _settings.setAutoCenter(false);
    _settings.setTrackDevice(false);
  }

  void _toggleAutoCenter() {
    if (_followingMe) {
      _stopFollowing();
      return;
    }
    _settings.setTrackDevice(false);
    _settings.setAutoCenter(true);
    _centerOnTarget();
  }

  void _toggleTrackDevice() {
    if (_followingDevice) {
      _stopFollowing();
      return;
    }
    _settings.setTrackDevice(true);
    _settings.setAutoCenter(true);
    _centerOnTarget();
  }

  void _centerOnTarget() {
    final target = _activeTarget();
    if (target == null) {
      _controller.requestLocation();
      return;
    }
    if (_mapReady) _mapController.move(target, 17);
  }

  void _selectPin(MapPin pin) {
    if (_mode == _MapMode.pick) return;
    setState(() {
      _selectedPin = pin;
    });
    if (_mapReady) _mapController.move(LatLng(pin.latitude, pin.longitude), 17);
  }

  void _enterEditModeFor(MapPin pin) {
    setState(() {
      _mode = _MapMode.pick;
      _pickTarget = MapPickTarget(
        localPath: pin.path,
        remotePath: pin.remotePath,
        displayName: pin.name,
        initialLatitude: pin.latitude,
        initialLongitude: pin.longitude,
      );
      _pickFollow = PickFollow.forTarget(_pickTarget);
      _selectedPin = null;
    });
    if (_mapReady) {
      _mapController.move(LatLng(pin.latitude, pin.longitude), 17);
    }
  }

  /// The picker's go-to-my-location button. Following again moves the map to
  /// the fix now when there is one, and when it lands when there is not.
  ///
  /// Unless a current fix is already in hand or a request is already running,
  /// it also asks for location again through
  /// [MapToolController.ensureLocation]: that raises the permission prompt,
  /// opens the system page for a permanent denial or a switched-off service,
  /// and retries a request that ended without a fix - which is also how a
  /// service switched off after the first request is found.
  void _goToMyLocation() {
    setState(_pickFollow.start);
    _maybeAutoCenter();
    final status = _controller.locationStatus;
    final hasFix = _controller.userPosition != null;
    if (status == MapLocationStatus.notSupported) return;
    if (status == MapLocationStatus.granted && hasFix) return;
    if (_locating || status == MapLocationStatus.requesting) {
      if (!hasFix) _showLocationNotice();
      return;
    }
    unawaited(
      guarded(
        '[Map] locate from the picker',
        _askForLocation,
        onFailure: (_) {
          if (!mounted) return;
          context.showNotification(
            context.l10n.mapLocationUnavailable,
            type: QNotificationType.warning,
          );
        },
      ),
    );
  }

  Future<void> _askForLocation() async {
    _locating = true;
    try {
      await _controller.ensureLocation();
    } finally {
      _locating = false;
    }
    if (!mounted) return;
    final settled =
        _controller.locationStatus == MapLocationStatus.granted &&
        _controller.userPosition != null;
    if (!settled) _showLocationNotice();
  }

  /// Why the picker has not gone to the user yet. Shown even when
  /// [MapToolController.ensureLocation] has just opened the system settings,
  /// because opening them can fail without a word, and the line says what to
  /// change there when it does not.
  void _showLocationNotice() {
    final l10n = context.l10n;
    final (message, type) = switch (_controller.locationStatus) {
      MapLocationStatus.idle ||
      MapLocationStatus.requesting ||
      MapLocationStatus.granted => (l10n.mapLocating, QNotificationType.info),
      MapLocationStatus.denied => (
        l10n.mapLocationDenied,
        QNotificationType.warning,
      ),
      MapLocationStatus.serviceDisabled => (
        l10n.mapLocationDisabled,
        QNotificationType.warning,
      ),
      MapLocationStatus.error => (
        l10n.mapLocationUnavailable,
        QNotificationType.warning,
      ),
      MapLocationStatus.notSupported => (null, null),
    };
    if (message == null || type == null) return;
    context.showNotification(message, type: type);
  }

  void _exitPickMode() {
    if (_openedInPickMode) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() {
      _mode = _MapMode.browse;
      _pickTarget = null;
    });
  }

  Future<void> _savePickedLocation() async {
    final target = _pickTarget;
    if (target == null || _saving) return;
    // Keeps the map on the spot being saved while the write runs, and there
    // if it fails.
    setState(() {
      _saving = true;
      _pickFollow.stop();
    });
    final center = _mapController.camera.center;
    final ok = await _controller.writeCoordinates(
      localPath: target.localPath,
      remotePath: target.remotePath,
      latitude: center.latitude,
      longitude: center.longitude,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (!ok) {
      context.showNotification(
        context.l10n.mapSaveLocationFailed,
        type: QNotificationType.error,
      );
      return;
    }
    final savedPath = target.localPath;
    if (_openedInPickMode) {
      Navigator.of(context).maybePop(true);
      return;
    }
    setState(() {
      _mode = _MapMode.browse;
      _pickTarget = null;
    });
    for (final p in _controller.pins) {
      if (p.path == savedPath) {
        setState(() => _selectedPin = p);
        if (_mapReady) _mapController.move(LatLng(p.latitude, p.longitude), 17);
        break;
      }
    }
    context.showNotification(
      context.l10n.mapLocationSaved,
      type: QNotificationType.good,
    );
  }

  @override
  Widget build(BuildContext context) {
    final firmwareColors = context.appColors;
    final effectiveDark = _settings.darkFor(firmwareColors.isDark);
    final mapColors = _resolveMapColors(firmwareColors, effectiveDark);

    final colorScheme =
        (effectiveDark ? const ColorScheme.dark() : const ColorScheme.light())
            .copyWith(
              primary: mapColors.accent,
              onPrimary: mapColors.onAccent,
              secondary: mapColors.info,
              surface: mapColors.card,
              onSurface: mapColors.textPrimary,
              error: mapColors.danger,
            );

    return Theme(
      data: Theme.of(context).copyWith(
        scaffoldBackgroundColor: mapColors.background,
        colorScheme: colorScheme,
        extensions: [mapColors],
      ),
      child: Builder(
        builder: (ctx) {
          final colors = ctx.appColors;
          return LayoutBuilder(
            builder: (_, constraints) {
              final wide = constraints.maxWidth >= 720;
              return Scaffold(
                backgroundColor: colors.background,
                body: wide
                    ? _buildDesktopLayout(colors)
                    : _buildMobileLayout(colors),
              );
            },
          );
        },
      ),
    );
  }

  static QAppColors _resolveMapColors(QAppColors current, bool dark) {
    if (dark == current.isDark) return current;
    return QAppColors.build(
      dark ? Brightness.dark : Brightness.light,
      current.accent,
    );
  }

  /// True while the browse mode has nothing to draw but a status screen.
  Widget? _buildBrowseGuard(QAppColors colors) {
    if (_mode != _MapMode.browse) return null;
    if (_controller.loading && _controller.pins.isEmpty) {
      return Center(child: CircularProgressIndicator(color: colors.accent));
    }
    final loadError = _controller.loadError;
    if (loadError != null && _controller.pins.isEmpty) {
      return ArchiveEmptyView(
        icon: Icons.map_outlined,
        title: context.l10n.mapNoPins,
        subtitle: loadError,
        actionLabel: context.l10n.mapTryAgain,
        onAction: _controller.loadFiles,
      );
    }
    return null;
  }

  Widget _buildDesktopLayout(QAppColors colors) {
    final guard = _buildBrowseGuard(colors);
    if (guard != null) return guard;
    final picking = _mode == _MapMode.pick;
    final showPanel = _panelOpen && !picking;

    return Stack(
      children: [
        _buildMapStack(
          colors,
          desktopMode: true,
          leftInset: showPanel ? kMapPanelWidth + 24 : 0,
        ),
        if (showPanel)
          Positioned(
            left: 12,
            top: kMapControl + 24,
            bottom: 12,
            width: kMapPanelWidth,
            child: Material(
              color: colors.card,
              elevation: 6,
              shadowColor: Colors.black38,
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: _MapPanel(
                pins: _sortedPins(),
                selected: _selectedPin,
                controller: _controller,
                colors: colors,
                onSelect: _selectPin,
                onClose: () => setState(() => _selectedPin = null),
                onEdit: _selectedPin != null
                    ? () => _enterEditModeFor(_selectedPin!)
                    : null,
                onCopyCoords: () => context.showNotification(
                  context.l10n.mapCoordinatesCopied,
                  type: QNotificationType.good,
                ),
              ),
            ),
          ),
        Positioned(
          left: 12,
          right: 12,
          top: 12,
          child: picking
              ? _buildPickControls(colors)
              : _buildBrowseControls(colors, withPanelToggle: true),
        ),
      ],
    );
  }

  Widget _buildMobileLayout(QAppColors colors) {
    final guard = _buildBrowseGuard(colors);
    if (guard != null) {
      return Padding(
        padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
        child: guard,
      );
    }
    final picking = _mode == _MapMode.pick;
    return Stack(
      children: [
        _buildMapStack(colors, desktopMode: false),
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
            child: Align(
              alignment: Alignment.topCenter,
              child: picking
                  ? _buildPickControls(colors)
                  : _buildBrowseControls(colors),
            ),
          ),
        ),
        if (!picking)
          Positioned.fill(
            child: _MapSheet(
              pins: _sortedPins(),
              selected: _selectedPin,
              controller: _controller,
              colors: colors,
              onSelect: _selectPin,
              onClose: () => setState(() => _selectedPin = null),
              onEdit: _selectedPin != null
                  ? () => _enterEditModeFor(_selectedPin!)
                  : null,
              onCopyCoords: () => context.showNotification(
                context.l10n.mapCoordinatesCopied,
                type: QNotificationType.good,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildBrowseControls(
    QAppColors colors, {
    bool withPanelToggle = false,
  }) {
    final canDismiss = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
    return Row(
      children: [
        if (canDismiss) ...[
          _MapControl(
            colors: colors,
            icon: Icons.arrow_back,
            tooltip: context.l10n.commonClose,
            onTap: () => Navigator.of(context).maybePop(),
          ),
          if (withPanelToggle) const SizedBox(width: 8),
        ],
        if (withPanelToggle)
          _MapControl(
            colors: colors,
            icon: _panelOpen
                ? Icons.menu_open_rounded
                : Icons.format_list_bulleted_rounded,
            tooltip: context.l10n.mapTitle,
            active: _panelOpen,
            onTap: () => setState(() => _panelOpen = !_panelOpen),
          ),
        const Spacer(),
        ..._mapControls(colors),
      ],
    );
  }

  /// The control group both hosts share, so a button never means one thing on
  /// the phone and another on the desktop.
  List<Widget> _mapControls(QAppColors colors) {
    return [
      _MapControl(
        colors: colors,
        icon: Icons.place,
        label: '${_controller.pins.length}',
        onTap: null,
      ),
      const SizedBox(width: 8),
      _MapControl(
        colors: colors,
        icon: Icons.my_location,
        tooltip: context.l10n.mapAutoCenter,
        active: _followingMe,
        onTap: _toggleAutoCenter,
      ),
      const SizedBox(width: 8),
      _MapControl(
        colors: colors,
        icon: Icons.settings_remote,
        tooltip: _controller.devicePosition != null
            ? context.l10n.mapTrackFlipper
            : context.l10n.mapNoDeviceLocation,
        active: _followingDevice,
        onTap: _controller.devicePosition == null ? null : _toggleTrackDevice,
      ),
      const SizedBox(width: 8),
      _MapControl(
        colors: colors,
        icon: Icons.refresh,
        tooltip: context.l10n.mapReloadFiles,
        onTap: _controller.loading ? null : _controller.loadFiles,
      ),
      const SizedBox(width: 8),
      _MapControl(
        colors: colors,
        icon: Icons.settings,
        tooltip: context.l10n.mapSettingsEntry,
        onTap: () => openRoute(context, AppRoute.mapSettings),
      ),
    ];
  }

  Widget _buildPickControls(QAppColors colors) {
    return Row(
      children: [
        _MapControl(
          colors: colors,
          icon: Icons.close,
          tooltip: context.l10n.commonCancel,
          onTap: _saving ? null : _exitPickMode,
        ),
        const Spacer(),
        if (_controller.locationStatus != MapLocationStatus.notSupported) ...[
          _MapControl(
            colors: colors,
            icon: Icons.my_location,
            tooltip: context.l10n.mapGoToMyLocation,
            active: _pickFollow.following,
            onTap: _saving ? null : _goToMyLocation,
          ),
          const SizedBox(width: 8),
        ],
        _MapControl(
          colors: colors,
          icon: Icons.check,
          label: context.l10n.mapSaveLocation,
          active: true,
          onTap: _saving ? null : _savePickedLocation,
        ),
      ],
    );
  }

  // Shared map Stack used by both mobile and desktop layouts
  Widget _buildMapStack(
    QAppColors colors, {
    required bool desktopMode,
    double leftInset = 0,
  }) {
    final picking = _mode == _MapMode.pick;
    // There is no app bar on either host: the floating controls own the top
    // strip, the sheet or the side panel owns the rest, and everything else is
    // inset past them.
    final sheet = (desktopMode || picking)
        ? 0.0
        : kMapSheetThin + MediaQuery.viewPaddingOf(context).bottom;
    final tiles = _settings.resolve(dark: colors.isDark);
    if (_failedTemplate != null && _failedTemplate != tiles.urlTemplate) {
      _failedTemplate = null;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncNotice(tiles));
    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: _initialCenter(),
            initialZoom: _initialZoom(),
            maxZoom: tiles.maxZoom,
            minZoom: 2,
            backgroundColor: colors.isDark
                ? const Color(0xFF1A1A1A)
                : const Color(0xFFFFFFFF),
            onMapReady: () {
              _mapReady = true;
              _maybeAutoCenter();
            },
            onPositionChanged: (_, hasGesture) {
              // First, because the picker's own moves arrive here too and
              // only [PickFollow] tells them from a move by hand.
              if (picking && _pickFollow.cameraMoved(byGesture: hasGesture)) {
                setState(() {});
              }
              if (!hasGesture) return;
              _userMovedMap = true;
              if (!_settings.autoCenter && !_settings.trackDevice) return;
              _stopFollowing();
            },
            onTap: picking
                ? null
                : (_, _) => setState(() => _selectedPin = null),
          ),
          children: [
            TileLayer(
              key: ValueKey(tiles.urlTemplate),
              tileProvider: _providerFor(tiles.urlTemplate),
              urlTemplate: tiles.urlTemplate,
              errorTileCallback: (_, _, _) => _reportTileFailure(tiles),
              subdomains: tiles.subdomains,
              userAgentPackageName: 'qunleashed',
              maxZoom: tiles.maxZoom,
              retinaMode:
                  tiles.retina &&
                  _settings.retina &&
                  RetinaMode.isHighDensity(context),
            ),
            MarkerLayer(
              markers: _buildMarkers(
                colors,
                hidePinId: picking ? _pickTarget?.localPath : null,
              ),
            ),
          ],
        ),
        if (picking) Positioned.fill(child: _buildPickOverlay(colors)),

        if (tiles.attribution.isNotEmpty)
          Positioned(
            left: leftInset + 6,
            bottom: sheet + 4,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.card.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                child: Text(
                  tiles.attribution,
                  style: TextStyle(color: colors.textMuted, fontSize: 9.5),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// Everything the map has to say goes through the one app-wide notification:
  /// the missing-key and dead-source notices, and the pick-mode hint. Keyed so
  /// a rebuild does not re-raise a notice that is already up.
  void _syncNotice(MapTileConfig tiles) {
    if (!mounted) return;

    final String? key;
    String message = '';
    var type = QNotificationType.warning;
    VoidCallback? onTap;

    if (_mode == _MapMode.pick) {
      key = 'pick';
      message = context.l10n.mapDragHint;
      type = QNotificationType.info;
    } else if (tiles.missingKey) {
      key = 'key';
      message = context.l10n.mapNeedsKeyTap;
      onTap = () => openRoute(context, AppRoute.mapSettings);
    } else if (_failedTemplate == tiles.urlTemplate) {
      key = 'dead:${tiles.urlTemplate}';
      message = context.l10n.mapSourceNotAnswering(tiles.label);
      onTap = () => openRoute(context, AppRoute.mapSettings);
    } else {
      key = null;
    }

    if (key == _noticeKey) return;
    _noticeKey = key;
    _notice?.close();
    _notice = null;
    if (key == null) return;

    _notice = context.showNotification(
      message,
      type: type,
      duration: const Duration(seconds: 3),
      onTap: onTap,
    );
  }

  NetworkTileProvider _providerFor(String template) {
    if (_tileSource != template || _tileProvider == null) {
      _tileSource = template;
      // Dart's HttpClient leaves maxConnectionsPerHost unbounded, so one pan
      // fires a hundred simultaneous TLS handshakes and the tile CDN drops the
      // overflow mid-handshake. Measured against this network: ~33 parallel
      // connections get through, the rest time out. Six per host, reused.
      // The outgoing client is deliberately *not* closed here, only in
      // `dispose`: closing it fails the dozens of requests a pan leaves in
      // flight with a message this app renames and therefore counts, which
      // would raise "source is not answering" about the source the user just
      // switched away from. `tile_http_client.dart` says it at length. Its
      // sockets go on their own after `idleTimeout`.
      _tileClient = tileHttpClient();
      _tileProvider = NetworkTileProvider(httpClient: _tileClient);
    }
    return _tileProvider!;
  }

  /// A single dropped tile means nothing — one stalled connection out of a
  /// screenful. The notice is for a source that has actually stopped answering,
  /// so it needs a run of failures to appear and clears itself once tiles start
  /// arriving again (a quiet spell with no new errors).
  void _reportTileFailure(MapTileConfig tiles) {
    _tileFailures++;
    _tileQuietTimer?.cancel();
    _tileQuietTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      _tileFailures = 0;
      if (_failedTemplate == null) return;
      setState(() => _failedTemplate = null);
    });

    if (_tileFailures < 8 || _failedTemplate == tiles.urlTemplate) return;
    _failedTemplate = tiles.urlTemplate;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  List<MapPin> _sortedPins() {
    final sorted = [..._controller.pins];
    sorted.sort((a, b) => a.category.index.compareTo(b.category.index));
    return sorted;
  }

  Widget _buildPickOverlay(QAppColors colors) {
    return IgnorePointer(
      child: Stack(
        children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 36),
              child: Icon(Icons.location_on, size: 44, color: colors.accent),
            ),
          ),
          Center(
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: colors.accent,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 1.5),
              ),
            ),
          ),
        ],
      ),
    );
  }

  LatLng _initialCenter() {
    if (_mode == _MapMode.pick) {
      final target = _pickTarget;
      if (target != null && target.hasCoordinates) {
        return LatLng(target.initialLatitude!, target.initialLongitude!);
      }
      final p = _controller.userPosition;
      if (p != null) return LatLng(p.latitude, p.longitude);
      return const LatLng(20, 0);
    }
    final selected = _selectedPin;
    if (selected != null) return LatLng(selected.latitude, selected.longitude);
    final p = _controller.userPosition;
    if (p != null) return LatLng(p.latitude, p.longitude);
    if (_controller.pins.isNotEmpty) {
      final first = _controller.pins.first;
      return LatLng(first.latitude, first.longitude);
    }
    return const LatLng(20, 0);
  }

  double _initialZoom() {
    if (_mode == _MapMode.pick) {
      if (_pickTarget?.hasCoordinates ?? false) return 17;
      final p = _controller.userPosition;
      if (p != null) return PickFollow.zoomForAccuracy(p.accuracy);
      // Nowhere to be yet: as far out as the map goes, rather than street
      // level at an arbitrary point.
      return 2;
    }
    if (_selectedPin != null) return 17;
    if (_controller.userPosition != null) return 16;
    if (_controller.pins.isNotEmpty) return 14;
    return 2;
  }

  List<Marker> _buildMarkers(QAppColors colors, {String? hidePinId}) {
    final list = <Marker>[];
    final p = _controller.userPosition;
    if (p != null) {
      final bearing = _controller.userBearingDegrees ?? 0;
      list.add(
        Marker(
          point: LatLng(p.latitude, p.longitude),
          width: 34,
          height: 34,
          child: Container(
            decoration: BoxDecoration(
              color: colors.accent,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 3),
              boxShadow: const [
                BoxShadow(color: Colors.black38, blurRadius: 4),
              ],
            ),
            child: Transform.rotate(
              angle: bearing * 3.1415926 / 180,
              child: const Icon(
                Icons.navigation,
                color: Colors.white,
                size: 20,
              ),
            ),
          ),
        ),
      );
    }
    final device = _controller.devicePosition;
    if (device != null && device.hasFix) {
      list.add(
        Marker(
          point: LatLng(device.latitude, device.longitude),
          width: 34,
          height: 34,
          child: Container(
            decoration: BoxDecoration(
              color: colors.info,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 3),
              boxShadow: const [
                BoxShadow(color: Colors.black38, blurRadius: 4),
              ],
            ),
            child: const Icon(Icons.gps_fixed, color: Colors.white, size: 18),
          ),
        ),
      );
    }
    final visiblePins = hidePinId == null
        ? _controller.pins
        : _controller.pins.where((pin) => pin.path != hidePinId).toList();
    final markerPoints = _spreadOverlappingPins(visiblePins);
    for (final entry in markerPoints.entries) {
      final pin = entry.key;
      final selected = _selectedPin?.id == pin.id;
      final pinColor = pin.category.color;
      list.add(
        Marker(
          point: entry.value,
          width: 42,
          height: 42,
          child: GestureDetector(
            onTap: () => _selectPin(pin),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: pinColor,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? Colors.white : pinColor,
                  width: selected ? 3 : 2,
                ),
                boxShadow: const [
                  BoxShadow(color: Colors.black38, blurRadius: 4),
                ],
              ),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: QSvg(_assetForPin(pin), color: Colors.white),
              ),
            ),
          ),
        ),
      );
    }
    return list;
  }

  Map<MapPin, LatLng> _spreadOverlappingPins(List<MapPin> pins) {
    final points = <MapPin, LatLng>{};
    final groups = <String, List<MapPin>>{};
    for (final pin in pins) {
      final key =
          '${pin.latitude.toStringAsFixed(5)}:${pin.longitude.toStringAsFixed(5)}';
      groups.putIfAbsent(key, () => <MapPin>[]).add(pin);
    }
    for (final group in groups.values) {
      if (group.length == 1) {
        final pin = group.first;
        points[pin] = LatLng(pin.latitude, pin.longitude);
        continue;
      }
      final centerLat =
          group.map((p) => p.latitude).reduce((a, b) => a + b) / group.length;
      final centerLon =
          group.map((p) => p.longitude).reduce((a, b) => a + b) / group.length;
      final radiusMeters = 10.0 + group.length.clamp(0, 8) * 2.0;
      for (var i = 0; i < group.length; i++) {
        final pin = group[i];
        final angle = (2 * 3.1415926 * i / group.length) - (3.1415926 / 2);
        points[pin] = _offsetLatLng(centerLat, centerLon, radiusMeters, angle);
      }
    }
    return points;
  }

  static LatLng _offsetLatLng(
    double latitude,
    double longitude,
    double meters,
    double angle,
  ) {
    const metersPerDegreeLatitude = 111320.0;
    final latRad = latitude * 3.1415926 / 180;
    final metersPerDegreeLongitude =
        metersPerDegreeLatitude * math.cos(latRad).abs().clamp(0.01, 1.0);
    final latOffset = math.sin(angle) * meters / metersPerDegreeLatitude;
    final lonOffset = math.cos(angle) * meters / metersPerDegreeLongitude;
    return LatLng(latitude + latOffset, longitude + lonOffset);
  }

  static String _assetForPin(MapPin pin) =>
      pin.category.assetFor(pin.extension);
}
