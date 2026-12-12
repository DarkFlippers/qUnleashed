import 'dart:async';

import 'package:flipperlib/flipperlib.dart';

import '../../guarded.dart';
import '../../logging.dart';

class GpsFix {
  const GpsFix({
    required this.latitude,
    required this.longitude,
    this.heading = 0,
    this.speed = 0,
    this.altitude = 0,
    this.accuracy = 0,
    this.satellites = 0,
  });

  factory GpsFix.fromLocation(Location location) => GpsFix(
    latitude: location.latitude / 1e7,
    longitude: location.longitude / 1e7,
    heading: location.heading / 100,
    speed: location.speed / 1000,
    altitude: location.altitude / 100,
    accuracy: location.accuracy / 1000,
    satellites: location.satellites,
  );

  final double latitude;
  final double longitude;
  final double heading;
  final double speed;
  final double altitude;
  final double accuracy;
  final int satellites;

  bool get hasFix => latitude != 0 || longitude != 0;
}

enum GpsReadiness { ready, notSupported, disabled, permissionDenied, unknown }

/// The time between fixes at [frequencyHz], which is at least one: the
/// responder clamps what the Flipper asks for.
Duration gpsInterval(int frequencyHz) =>
    Duration(milliseconds: (1000 / frequencyHz).round());

abstract class GpsLocationProvider {
  Future<GpsReadiness> ensureReady();

  Stream<GpsFix> watch(int frequencyHz);

  Future<GpsFix?> current();

  /// How long a fix from [watch] still describes where the phone is when no
  /// newer one has come, or null when it does until a newer one comes.
  ///
  /// Null where the platform reports movement, so a quiet stream means the
  /// phone has not moved. A duration where it reports at a fixed rate, so a
  /// quiet stream means it has stopped, and its last fix is a position the
  /// phone may have left. #649.
  Duration? fixLifetime(int frequencyHz);
}

/// Sends the provider's fixes on at no more than [_hz] a second, and repeats
/// the last one every [_heartbeat] while no new one comes, for as long as it
/// is still current.
///
/// Repeated because the firmware's example GPS app gives up on a stream that
/// sends nothing for five seconds (`GPS_STREAM_TIMEOUT_MS` in
/// `applications/examples/example_gps/gps_stream.c`), and
/// a phone standing still on a platform that reports movement sends nothing.
/// For as long as it is current because on Android a quiet stream has
/// stopped, and the repeat would tell the Flipper the phone is where it was.
///
/// Timed with timers rather than a stopwatch, so a test's fake clock drives
/// all of it.
class _GpsStreamPump {
  _GpsStreamPump({
    required this._provider,
    required this._hz,
    required this._onFix,
  }) : _lifetime = _provider.fixLifetime(_hz);

  static const Duration _heartbeat = Duration(seconds: 2);

  final GpsLocationProvider _provider;
  final int _hz;
  final void Function(GpsFix) _onFix;
  final Duration? _lifetime;

  StreamSubscription<GpsFix>? _sub;

  /// Running from each send until the next may go: a fix that arrives in the
  /// meantime waits in [_pending], and only the latest is sent.
  Timer? _cooldown;
  Timer? _beat;

  /// Running from each fix the provider gives until [_lifetime] has passed.
  Timer? _current;
  bool _stale = false;
  GpsFix? _pending;

  void start() {
    _sub = _provider
        .watch(_hz)
        .listen(
          _onPosition,
          // cancelOnError leaves the Flipper with no further fixes, and
          // the platform stream has no other channel.
          onError: (Object error) =>
              LogService.warn('[GPS] location stream error: $error'),
        );
  }

  void _onPosition(GpsFix fix) {
    _pending = fix;
    _stale = false;
    final lifetime = _lifetime;
    if (lifetime != null) {
      _current?.cancel();
      _current = Timer(lifetime, () => _stale = true);
    }
    if (_cooldown == null) _flush();
  }

  void _flush() {
    final fix = _pending;
    if (fix == null) return;
    _pending = null;
    _emit(fix);
  }

  void _emit(GpsFix fix) {
    _cooldown?.cancel();
    _cooldown = Timer(gpsInterval(_hz), () {
      _cooldown = null;
      _flush();
    });
    _beat?.cancel();
    _beat = Timer(_heartbeat, () {
      if (!_stale) _emit(fix);
    });
    _onFix(fix);
  }

  Future<void> stop() async {
    _cooldown?.cancel();
    _cooldown = null;
    _beat?.cancel();
    _beat = null;
    _current?.cancel();
    _current = null;
    await _sub?.cancel();
    _sub = null;
  }
}

class FlipperGpsResponder {
  FlipperGpsResponder(this._client, this._provider);

  static const int minFrequency = 1;
  static const int maxFrequency = 10;

  final FlipperClient _client;
  final GpsLocationProvider _provider;

  StreamSubscription<Main>? _notifications;
  StreamSubscription<FlipperConnectionState>? _connection;
  _GpsStreamPump? _pump;
  int? _streamFrequency;

  /// The Flipper that asked for location, held for as long as it is being sent.
  ///
  /// A responder answers the device that spoke to it. Once a stream is running
  /// nothing further arrives to say who it is for, so without this the fixes
  /// would go to whichever Flipper happened to be active - one that never asked
  /// and has no GPS app open - while the one that did asked would go quiet.
  FlipperSessionBinding? _binding;

  Future<void> _reply(Future<void> Function() send) {
    final binding = _binding;
    return binding == null ? send() : binding.run(send);
  }

  void attach() {
    _notifications ??= _client.notificationStream.listen(_onNotification);
    _connection ??= _client.connectionStream.listen(_onConnection);
  }

  Future<void> detach() async {
    await _stopStream();
    final notifications = _notifications;
    final connection = _connection;
    _notifications = null;
    _connection = null;
    await notifications?.cancel();
    await connection?.cancel();
  }

  void _onConnection(FlipperConnectionState state) {
    // Judged by the held session, not the active one: after a switch the state
    // describes a different Flipper, and its being ready says nothing about
    // whether the one receiving the fixes still is.
    final binding = _binding;
    if (binding != null ? !binding.isAlive : !state.rpcReady) {
      unawaited(guarded('[GPS] stop stream on link change', _stopStream));
    }
  }

  void _onNotification(Main frame) {
    if (frame.hasGpsStreamStartRequest()) {
      unawaited(
        guarded(
          '[GPS] stream start',
          () => _onStreamStart(frame.gpsStreamStartRequest.frequency),
        ),
      );
    } else if (frame.hasGpsStreamStopRequest()) {
      unawaited(guarded('[GPS] stream stop', _stopStream));
    } else if (frame.hasGpsLocationRequest()) {
      unawaited(guarded('[GPS] location request', _onLocationRequest));
    }
  }

  Future<void> _onStreamStart(int frequency) async {
    _binding ??= _client.bindCurrentSession();
    final hz = frequency.clamp(minFrequency, maxFrequency);
    if (_streamFrequency == hz) return;
    _streamFrequency = hz;
    if (!await _ensureReady()) {
      if (_streamFrequency == hz) _streamFrequency = null;
      return;
    }
    if (_streamFrequency != hz) return;
    await _stopPump();
    _pump = _GpsStreamPump(
      provider: _provider,
      hz: hz,
      onFix: (fix) =>
          unawaited(guarded('[GPS] send fix', () => _sendLocation(fix))),
    )..start();
  }

  Future<void> _onLocationRequest() async {
    if (!await _ensureReady()) return;
    final fix = await _provider.current();
    if (fix != null) await _sendLocation(fix);
  }

  Future<bool> _ensureReady() async {
    GpsReadiness readiness;
    try {
      readiness = await _provider.ensureReady();
    } catch (error) {
      LogService.warn('[GPS] readiness check failed: $error');
      readiness = GpsReadiness.unknown;
    }
    switch (readiness) {
      case GpsReadiness.ready:
        return true;
      case GpsReadiness.notSupported:
        await _sendError(CommandStatus.ERROR_GPS_NOT_SUPPORTED);
        return false;
      case GpsReadiness.disabled:
        await _sendError(CommandStatus.ERROR_GPS_DISABLED);
        return false;
      case GpsReadiness.permissionDenied:
        await _sendError(CommandStatus.ERROR_GPS_NO_PERMISSION);
        return false;
      case GpsReadiness.unknown:
        await _sendError(CommandStatus.ERROR_GPS_UNKNOWN);
        return false;
    }
  }

  Future<void> _stopStream() async {
    _streamFrequency = null;
    // Released with the stream: nothing is being sent any more, so a later
    // one-off request binds whichever Flipper asks for it next.
    _binding = null;
    await _stopPump();
  }

  Future<void> _stopPump() async {
    final pump = _pump;
    _pump = null;
    await pump?.stop();
  }

  static int _scaleUnsigned(double value, double factor) =>
      value.isFinite && value > 0 ? (value * factor).round() : 0;

  Future<void> _sendLocation(GpsFix fix) async {
    final location = Location(
      latitude: (fix.latitude * 1e7).round(),
      longitude: (fix.longitude * 1e7).round(),
      altitude: (fix.altitude * 100).round(),
      speed: _scaleUnsigned(fix.speed, 1000),
      heading: _scaleUnsigned(fix.heading, 100),
      accuracy: _scaleUnsigned(fix.accuracy, 1000),
      satellites: fix.satellites,
    );
    try {
      // Bound work, so not foreground - and ordinary rather than background,
      // because a fix is one small frame the device is waiting on, not bulk.
      await _reply(
        () => _client.sendRpc(
          Main(gpsLocation: location),
          priority: FlipperRequestPriority.unattended,
        ),
      );
    } catch (error) {
      // Stays at info: one of these goes out per fix, for as long as the
      // device is asking. A link that has gone would be a report a second,
      // which buries every other failure in the channel it shares.
      LogService.info('[GPS] failed to send location: $error');
    }
  }

  Future<void> _sendError(CommandStatus status) async {
    try {
      await _reply(
        () => _client.sendRpc(
          Main(commandStatus: status, gpsLocation: Location()),
        ),
      );
    } catch (error) {
      // Stays at info: this is the report of a report, on the same link that
      // has just failed to carry one.
      LogService.info('[GPS] failed to send error ${status.name}: $error');
    }
  }
}

extension FlipperGpsApi on FlipperClient {
  FlipperGpsResponder attachGpsResponder(GpsLocationProvider provider) {
    final responder = FlipperGpsResponder(this, provider);
    responder.attach();
    return responder;
  }

  Stream<GpsFix> flipperLocationStream() {
    return notificationStream.transform(
      StreamTransformer<Main, GpsFix>.fromHandlers(
        handleData: (frame, sink) {
          if (frame.hasGpsLocation()) {
            sink.add(GpsFix.fromLocation(frame.gpsLocation));
          }
        },
      ),
    );
  }
}
