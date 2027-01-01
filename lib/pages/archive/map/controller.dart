import '../../../services/localization/l10n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:math' as math;

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';

import '../../../services/location/position_feed.dart';
import '../../../services/logging.dart';
import '../../../services/rpc/gps/gps_responder.dart';
import '../../../components/archive/parser.dart';
import '../../../services/archive/storage.dart';
import '../../../services/storage/overwrite.dart';
import '../../../components/archive/category.dart';
import '../../../components/archive/models/pin.dart';
import 'data/settings.dart';

enum MapLocationStatus {
  idle,
  requesting,
  granted,
  denied,
  serviceDisabled,
  notSupported,
  error,
}

class MapToolController extends ChangeNotifier with WidgetsBindingObserver {
  MapToolController({
    required this._client,
    required this._positions,
    ArchiveStorage? storage,
  }) : _storage = storage ?? ArchiveStorage();

  /// How far the phone has to move before the map takes a new position from
  /// the stream. The feed reports every fix, so this filter is applied here:
  /// the page rebuilds on each one.
  static const double _minMoveMeters = 5;

  final ArchiveStorage _storage;
  final FlipperClient _client;

  /// Shared with the Flipper's GPS feed. #649.
  final PositionFeed _positions;
  final MapSettings _settings = MapSettings.instance;
  bool _scanSubfolders = MapSettings.instance.scanSubfolders;

  bool _disposed = false;

  bool _loading = false;
  String? _loadError;
  List<MapPin> _pins = const [];
  MapLocationStatus _locationStatus = MapLocationStatus.idle;
  String? _locationError;
  bool _permanentlyDenied = false;
  Position? _userPosition;
  bool _userPositionFresh = false;
  Future<void>? _inFlight;
  Position? _previousUserPosition;
  double? _userBearingDegrees;
  GpsFix? _devicePosition;
  StreamSubscription<Position>? _posSub;
  StreamSubscription<FlipperConnectionState>? _connSub;
  StreamSubscription<Map<String, String>>? _deviceInfoSub;
  StreamSubscription<GpsFix>? _deviceLocSub;

  bool get loading => _loading;
  String? get loadError => _loadError;
  List<MapPin> get pins => _pins;
  MapLocationStatus get locationStatus => _locationStatus;
  String? get locationError => _locationError;
  bool get permanentlyDenied => _permanentlyDenied;
  Position? get userPosition => _userPosition;

  /// Whether [userPosition] came from a request for the current position or
  /// from the position stream, rather than from the platform's last known
  /// position, which can be hours old.
  bool get hasFreshFix => _userPositionFresh;
  double? get userBearingDegrees => _userBearingDegrees;
  GpsFix? get devicePosition => _devicePosition;
  bool get isFlipperConnected => _client.isConnected;

  /// Every state change funnels through here: the async paths below outlive the
  /// page whenever it is closed mid-request, and a bare notifyListeners() on a
  /// disposed ChangeNotifier throws.
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> initialize() async {
    WidgetsBinding.instance.addObserver(this);
    _connSub ??= _client.connectionStream.listen(_onConnectionChange);
    _deviceInfoSub ??= _client.deviceInfoUpdates.listen(_onDeviceInfo);
    _deviceLocSub ??= _client.flipperLocationStream().listen(_onDeviceLocation);
    await _settings.load();
    _scanSubfolders = _settings.scanSubfolders;
    _settings.addListener(_onSettingsChanged);
    await loadFiles();
    await requestLocation();
  }

  /// Retries the location handshake when the app comes back to the foreground:
  /// the user may have just granted the permission or switched GPS on in the
  /// system settings, and nothing else would tell us about it.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed || state != AppLifecycleState.resumed) return;
    switch (_locationStatus) {
      case MapLocationStatus.denied:
      case MapLocationStatus.serviceDisabled:
      case MapLocationStatus.error:
        requestLocation();
      case MapLocationStatus.idle:
      case MapLocationStatus.requesting:
      case MapLocationStatus.granted:
      case MapLocationStatus.notSupported:
        break;
    }
  }

  /// Only the scan mode matters here: everything else the settings hold is
  /// about tiles, and rereading the archive for a style change would be waste.
  void _onSettingsChanged() {
    if (_disposed || _settings.scanSubfolders == _scanSubfolders) return;
    _scanSubfolders = _settings.scanSubfolders;
    loadFiles();
  }

  void _onDeviceLocation(GpsFix fix) {
    if (_disposed || !fix.hasFix) return;
    _devicePosition = fix;
    _notify();
  }

  void _onConnectionChange(FlipperConnectionState s) {
    if (_disposed) return;
    if (s.connected && s.device != null) {
      loadFiles();
    } else if (!s.connected && _devicePosition != null) {
      _devicePosition = null;
      _notify();
    }
  }

  void _onDeviceInfo(Map<String, String> patch) {
    if (_disposed) return;
    final name = patch['hardware_name'] ?? patch['device_name'];
    if (name != null && name.isNotEmpty) {
      loadFiles();
    }
  }

  Future<String?> _resolveDeviceName() async {
    final connected = _client.getName();
    if (connected != null && connected.isNotEmpty) return connected;
    return _storage.readLastDeviceName();
  }

  Future<void> loadFiles() async {
    if (_disposed) return;
    _loading = true;
    _loadError = null;
    _notify();
    try {
      final deviceName = await _resolveDeviceName();
      if (_disposed) return;
      if (deviceName == null || deviceName.isEmpty) {
        _pins = const [];
        _loadError = l10n.mapNoSyncedFlipper;
        return;
      }
      final entries = await _storage.listAll(
        deviceName,
        includeSubfolders: _scanSubfolders,
      );
      if (_disposed) return;
      final out = <MapPin>[];
      for (final entry in entries) {
        if (!entry.category.locationSupport) continue;
        final pin = await _parseFile(entry);
        if (pin != null) out.add(pin);
      }
      _pins = out;
    } catch (e) {
      _loadError = '$e';
    } finally {
      _loading = false;
      _notify();
    }
  }

  String _remotePathFor(LocalKeyEntry entry) {
    final fileName = '${entry.name}.${entry.extension}';
    final dir = ArchiveCategory.remoteDirOf(entry.flipperDir);
    if (entry.subFolder.isEmpty) return '$dir/$fileName';
    return '$dir/${entry.subFolder}/$fileName';
  }

  Future<MapPin?> _parseFile(LocalKeyEntry entry) async {
    try {
      final file = io.File(entry.path);
      if (!await file.exists()) return null;
      final content = await file.readAsString();

      // Parse geo-coordinates (not handled by archive metadata parser)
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
      if (lat == null || lon == null) return null;
      if (lat == 0 && lon == 0) return null;

      final meta = await parseArchiveKeyMeta(entry.category, entry.path);
      return MapPin(
        id: entry.path,
        name: entry.name,
        path: entry.path,
        fileName: '${entry.name}.${entry.extension}',
        extension: entry.extension.toLowerCase(),
        subFolder: entry.subFolder,
        category: entry.category,
        remotePath: _remotePathFor(entry),
        latitude: lat,
        longitude: lon,
        content: content,
        frequency: meta?.meta['frequency'],
        protocol: meta?.protocol,
        bit: meta?.meta['bit'],
        uid: meta?.meta['uid'],
        key: meta?.meta['data'],
        keyType: meta?.meta['key_type'],
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> writeCoordinates({
    required String localPath,
    String? remotePath,
    required double latitude,
    required double longitude,
  }) async {
    try {
      final file = io.File(localPath);
      if (!await file.exists()) return false;
      final original = await file.readAsString();
      final updated = utf8.encode(
        _patchCoordinates(original, latitude, longitude),
      );
      overwriteSync(file, updated);
      if (remotePath != null && remotePath.isNotEmpty && _client.isConnected) {
        try {
          // The copy on the device belongs to the Flipper the file was opened
          // from, so the write goes back to that one.
          await _client.runTask(
            FlipperRequestPriority.background,
            () => _client.storageWriteChunked(remotePath, updated),
          );
        } catch (e) {
          // The copy on the phone has the new coordinates and the save
          // reports success, so the pin moves on screen and stays moved. The
          // Flipper still holds the old ones, and nothing says the two have
          // come apart.
          LogService.warn('[Map] saved "$remotePath" locally only: $e');
        }
      }
      await loadFiles();
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _patchCoordinates(
    String original,
    double latitude,
    double longitude,
  ) {
    final latStr = latitude.toStringAsFixed(6);
    final lonStr = longitude.toStringAsFixed(6);
    final lines = original.split('\n');
    final out = <String>[];
    var wroteLat = false;
    var wroteLon = false;
    for (final raw in lines) {
      final colon = raw.indexOf(':');
      if (colon > 0) {
        final key = raw.substring(0, colon).trim().toLowerCase();
        if (key == 'lat' || key == 'latitude' || key == 'latitute') {
          out.add('${raw.substring(0, colon)}: $latStr');
          wroteLat = true;
          continue;
        }
        if (key == 'lon' || key == 'lng' || key == 'longitude') {
          out.add('${raw.substring(0, colon)}: $lonStr');
          wroteLon = true;
          continue;
        }
      }
      out.add(raw);
    }
    if (!wroteLat || !wroteLon) {
      while (out.isNotEmpty && out.last.trim().isEmpty) {
        out.removeLast();
      }
      if (!wroteLat) out.add('Lat: $latStr');
      if (!wroteLon) out.add('Lon: $lonStr');
      out.add('');
    }
    return out.join('\n');
  }

  /// A call while a request is running joins it rather than starting a
  /// second one. The status cannot tell: it turns granted before the wait of
  /// up to 12 s for the current position.
  Future<void> requestLocation() {
    if (_disposed) return Future.value();
    return _inFlight ??= _requestLocation().whenComplete(
      () => _inFlight = null,
    );
  }

  Future<void> _requestLocation() async {
    _locationStatus = MapLocationStatus.requesting;
    _locationError = null;
    _notify();
    try {
      // Permission first, service second. Probing the service up front meant a
      // phone with GPS switched off — and a desktop build that had never been
      // authorised — bailed out before the system prompt was ever raised.
      var permission = await Geolocator.checkPermission();
      if (_disposed) return;
      if (permission == LocationPermission.denied) {
        // A prompt that never reaches the screen would otherwise wedge the
        // controller in `requesting` and make every later retry a no-op.
        permission = await Geolocator.requestPermission().timeout(
          const Duration(seconds: 90),
          onTimeout: () => LocationPermission.denied,
        );
      }
      if (_disposed) return;
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _permanentlyDenied = permission == LocationPermission.deniedForever;
        _locationStatus = MapLocationStatus.denied;
        _locationError = l10n.mapLocationDenied;
        _notify();
        return;
      }
      _permanentlyDenied = false;

      // A cached fix lets the map centre and distances appear immediately,
      // before the first GNSS lock lands. Only while there is no position at
      // all: a later request would otherwise swap a fix already in hand for
      // an older one.
      if (_userPosition == null) {
        final cached = await Geolocator.getLastKnownPosition();
        if (_disposed) return;
        if (cached != null) _setUserPosition(cached, fresh: false);
      }

      final serviceOn = await Geolocator.isLocationServiceEnabled();
      if (_disposed) return;
      if (!serviceOn) {
        _locationStatus = MapLocationStatus.serviceDisabled;
        _locationError = l10n.mapLocationDisabled;
        _notify();
        return;
      }

      _locationStatus = MapLocationStatus.granted;
      _notify();

      try {
        final pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 12),
          ),
        );
        if (_disposed) return;
        _setUserPosition(pos, fresh: true);
        _notify();
      } on TimeoutException {
        // No fresh fix yet; the stream below keeps trying.
      } catch (e) {
        // Also leaves no fresh fix, which the location picker reports as
        // "could not get your location" - the cause is kept here.
        LogService.caught('[Map] current position failed: $e');
      }

      if (_disposed) return;
      // Taken before suspending, and the field cleared, because awaiting here
      // is a suspension point this code did not have. dispose() landing inside
      // it cancels whatever _posSub holds - the old subscription - and the
      // assignment below would then leave a new one running with nobody to
      // cancel it. A second requestLocation() joins the first, so two runs
      // cannot do this to each other.
      //
      // Awaited so the feed has finished with the old subscription before
      // this one asks. Delivery stops at the call either way.
      final previous = _posSub;
      _posSub = null;
      await previous?.cancel();
      if (_disposed) return;
      // Five seconds is what Android gave the map before the feed: the
      // platform's default interval when none was asked for.
      _posSub = _positions
          .watch(const PositionDemand(interval: Duration(seconds: 5)))
          .listen(
            (position) {
              if (_disposed || _movedLessThanFilter(position)) return;
              _setUserPosition(position, fresh: true);
              _notify();
            },
            // Not Core Location's "not known yet", which the plugin drops.
            // What comes here is a failure, such as location switched off
            // while the map is open: the position on it then stands still,
            // and nothing on the page says so.
            onError: (Object e) =>
                LogService.caught('[Map] location stream failed: $e'),
          );
    } on MissingPluginException {
      _locationStatus = MapLocationStatus.notSupported;
      _notify();
    } on UnimplementedError {
      _locationStatus = MapLocationStatus.notSupported;
      _notify();
    } catch (e) {
      // The location picker answers this with a fixed "could not get your
      // location", so the platform's own words are kept here or nowhere.
      LogService.caught('[Map] location request failed: $e');
      _locationStatus = MapLocationStatus.error;
      _locationError = '$e';
      _notify();
    }
  }

  /// Asks for location and, when asking cannot help — a permanent denial or a
  /// switched-off service, where the OS raises no prompt at all — hands the
  /// user over to the system page that can.
  Future<void> ensureLocation() async {
    await requestLocation();
    if (_locationStatus == MapLocationStatus.granted ||
        _locationStatus == MapLocationStatus.notSupported) {
      return;
    }
    if (_permanentlyDenied ||
        _locationStatus == MapLocationStatus.serviceDisabled) {
      await openLocationSettings();
    }
  }

  /// Opens the system page where the user can undo a permanent denial or switch
  /// the location service back on.
  Future<void> openLocationSettings() {
    return _permanentlyDenied
        ? Geolocator.openAppSettings()
        : Geolocator.openLocationSettings();
  }

  double? distanceMetersTo(MapPin pin) {
    final p = _userPosition;
    if (p == null) return null;
    return _haversine(p.latitude, p.longitude, pin.latitude, pin.longitude);
  }

  double? bearingDegreesTo(MapPin pin) {
    final p = _userPosition;
    if (p == null) return null;
    return _bearing(p.latitude, p.longitude, pin.latitude, pin.longitude);
  }

  /// Whether [position] is within [_minMoveMeters] of a fresh fix already in
  /// hand. A position from the platform's last-known cache is always
  /// replaced, wherever the new one is.
  bool _movedLessThanFilter(Position position) {
    final current = _userPosition;
    if (current == null || !_userPositionFresh) return false;
    return _haversine(
          current.latitude,
          current.longitude,
          position.latitude,
          position.longitude,
        ) <
        _minMoveMeters;
  }

  void _setUserPosition(Position position, {required bool fresh}) {
    _userPositionFresh = fresh;
    _previousUserPosition = _userPosition;
    _userPosition = position;
    _userBearingDegrees = _resolveUserBearing(position, _previousUserPosition);
  }

  double? _resolveUserBearing(Position current, Position? previous) {
    if (current.heading.isFinite && current.heading >= 0) {
      return current.heading;
    }
    if (previous == null) return _userBearingDegrees;
    final distance = _haversine(
      previous.latitude,
      previous.longitude,
      current.latitude,
      current.longitude,
    );
    if (distance < 1) return _userBearingDegrees;
    return _bearing(
      previous.latitude,
      previous.longitude,
      current.latitude,
      current.longitude,
    );
  }

  static double _haversine(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final dLat = _rad(lat2 - lat1);
    final dLon = _rad(lon2 - lon1);
    final a =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_rad(lat1)) *
            math.cos(_rad(lat2)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return r * c;
  }

  static double _bearing(double lat1, double lon1, double lat2, double lon2) {
    final phi1 = _rad(lat1);
    final phi2 = _rad(lat2);
    final dl = _rad(lon2 - lon1);
    final y = math.sin(dl) * math.cos(phi2);
    final x =
        math.cos(phi1) * math.sin(phi2) -
        math.sin(phi1) * math.cos(phi2) * math.cos(dl);
    final brng = math.atan2(y, x) * 180 / math.pi;
    return (brng + 360) % 360;
  }

  static double _rad(double deg) => deg * math.pi / 180.0;

  static String formatDistance(double meters) {
    if (meters < 1000) return l10n.mapMeters(meters.round());
    return l10n.mapKilometers(
      (meters / 1000).toStringAsFixed(meters < 10000 ? 2 : 1),
    );
  }

  static String formatWalkTime(double meters) {
    final seconds = meters / 1.4;
    if (seconds < 60) return l10n.mapWalkSeconds(seconds.round());
    final minutes = seconds / 60;
    if (minutes < 60) return l10n.mapWalkMinutes(minutes.round());
    final hours = minutes / 60;
    return l10n.mapWalkHours(hours.toStringAsFixed(1));
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _settings.removeListener(_onSettingsChanged);
    _posSub?.cancel();
    _connSub?.cancel();
    _deviceInfoSub?.cancel();
    _deviceLocSub?.cancel();
    super.dispose();
  }
}

extension ArchiveCategoryRemoteX on ArchiveCategory {
  String remotePathFor({required String subFolder, required String fileName}) {
    if (subFolder.isEmpty) return '$remoteDir/$fileName';
    return '$remoteDir/$subFolder/$fileName';
  }
}
