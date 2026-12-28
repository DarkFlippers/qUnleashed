// What counts as a fix in hand for the location picker's button (#620).
//
// The platform's last known position lands first and can be hours old. Had it
// counted, a request that ended without a fix - a GNSS lock that does not come
// indoors - would leave the button jumping to that position without asking
// again. `hasFreshFix` is what the button reads, so each place a position
// comes from is pinned below.
//
// Driven through the geolocator channel, as `gps_readiness_test.dart` is. The
// Dart plugin registrant does run under `flutter test`, but only for the host
// OS: on Linux (CI) and on Windows, neither of which has a Dart geolocator
// class, `MethodChannelGeolocator` stays and these mocks are reached. On a
// macOS host `GeolocatorApple` replaces it and they are not.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/location/position_feed.dart';
import 'package:qunleashed/pages/archive/map/controller.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';

/// `requestLocation` never touches the Flipper.
class _NoFlipper implements FlipperClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, Object?> _position(double latitude, double longitude) => {
  'latitude': latitude,
  'longitude': longitude,
  'accuracy': 10.0,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('flutter.baseflow.com/geolocator');
  const updates = EventChannel('flutter.baseflow.com/geolocator_updates');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// Location allowed and switched on, with a last known position of (50, 30).
  /// [onCurrent] answers the request for a current position; [onListen] is
  /// where the position stream can deliver.
  void mockGeolocator({
    required Future<Object?> Function() onCurrent,
    void Function(MockStreamHandlerEventSink sink)? onListen,
  }) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'checkPermission':
          return 3;
        case 'getLastKnownPosition':
          return _position(50, 30);
        case 'isLocationServiceEnabled':
          return true;
        case 'getCurrentPosition':
          return onCurrent();
      }
      throw MissingPluginException('no mock for ${call.method}');
    });
    messenger.setMockStreamHandler(
      updates,
      MockStreamHandler.inline(onListen: (_, sink) => onListen?.call(sink)),
    );
  }

  setUp(recordKeptLines);

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockStreamHandler(updates, null);
  });

  MapToolController controller() {
    final controller = MapToolController(
      client: _NoFlipper(),
      positions: PositionFeed(),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  test(
    'the last known position is not a fresh fix, the current one is',
    () async {
      final asked = Completer<void>();
      final current = Completer<Object?>();
      mockGeolocator(
        onCurrent: () {
          asked.complete();
          return current.future;
        },
      );
      final map = controller();

      final request = map.requestLocation();
      await asked.future;

      expect(map.userPosition?.latitude, 50);
      expect(map.hasFreshFix, isFalse);

      current.complete(_position(50.001, 30.002));
      await request;

      expect(map.userPosition?.latitude, 50.001);
      expect(map.hasFreshFix, isTrue);
    },
  );

  // Permission granted, the service on, and no fix: the status reads granted,
  // which is why the button cannot go by it alone. The picker then says it
  // could not get the location, so a failure other than the time limit is
  // kept; the time limit itself is the next case.
  test('a request whose current position fails leaves no fresh fix, and '
      'keeps why', () async {
    mockGeolocator(
      onCurrent: () async =>
          throw PlatformException(code: 'ERROR', message: 'no receiver'),
    );
    final map = controller();

    await map.requestLocation();

    expect(map.locationStatus, MapLocationStatus.granted);
    expect(map.userPosition?.latitude, 50);
    expect(map.hasFreshFix, isFalse);
    expect(keptLevels, [KeptLevel.caught]);
    expect(keptLines.single, contains('[Map] current position failed'));
    expect(keptLines.single, contains('no receiver'));
  });

  // The time limit is the indoor case, the common one, and every request
  // without a lock ends in it: a line per request would fill the kept buffer
  // with nothing anybody could act on. It is a Dart `TimeoutException`,
  // raised on this side by the 12 s `timeLimit`, so a request that is never
  // answered reaches it on a fake clock.
  testWidgets('a current position that runs out of time is left quiet', (
    tester,
  ) async {
    mockGeolocator(onCurrent: () => Completer<Object?>().future);
    final map = controller();
    var ended = false;
    unawaited(map.requestLocation().then((_) => ended = true));

    await tester.pump(const Duration(seconds: 11));
    expect(ended, isFalse, reason: 'still inside the time limit');
    await tester.pump(const Duration(seconds: 2));

    expect(ended, isTrue);
    expect(map.hasFreshFix, isFalse);
    expect(keptLines, isEmpty);
  });

  test('a fix the stream delivers later is fresh', () async {
    mockGeolocator(
      onCurrent: () async =>
          throw PlatformException(code: 'ERROR', message: 'no receiver'),
      onListen: (sink) => sink.success(_position(50.002, 30.004)),
    );
    final map = controller();
    // Waited for rather than pumped a fixed number of turns: the fix reaches
    // the controller through the position feed and the channel mock, and how
    // many event-loop turns that takes is theirs, not what this pins.
    final streamed = Completer<void>();
    map.addListener(() {
      if (map.userPosition?.latitude == 50.002 && !streamed.isCompleted) {
        streamed.complete();
      }
    });

    await map.requestLocation();
    await streamed.future.timeout(const Duration(seconds: 5));

    expect(map.userPosition?.latitude, 50.002);
    expect(map.hasFreshFix, isTrue);
  });

  // Location switched off while the map is open, as Android reports it. The
  // page keeps the position it has and says nothing, so the line is the only
  // record of why the map stopped following.
  test('a stream that fails is kept, once however often it says so', () async {
    late MockStreamHandlerEventSink stream;
    final listening = Completer<void>();
    mockGeolocator(
      onCurrent: () async => _position(50.001, 30),
      onListen: (sink) {
        stream = sink;
        listening.complete();
      },
    );
    final map = controller();
    await map.requestLocation();
    await listening.future.timeout(const Duration(seconds: 5));

    for (var i = 0; i < 3; i++) {
      stream.error(code: 'LOCATION_SERVICES_DISABLED');
    }
    await pumpEventQueue();

    expect(keptLevels, [KeptLevel.caught]);
    expect(keptLines.single, contains('[Map] location stream failed'));
    expect(map.locationStatus, MapLocationStatus.granted);
    expect(map.userPosition?.latitude, 50.001);
  });

  // The position feed reports every fix, where the map used to ask the
  // platform for a five-metre filter (#649). It applies the filter itself,
  // because the page rebuilds on each position it takes.
  //
  // Measured from the fix the map holds: not from the last one streamed,
  // which a slow walk would keep within five metres of for ever, and not from
  // the last known position, which is somewhere else.
  test(
    'a streamed fix within five metres of the fresh one is not taken',
    () async {
      late MockStreamHandlerEventSink stream;
      final listening = Completer<void>();
      mockGeolocator(
        onCurrent: () async => _position(50.001, 30),
        onListen: (sink) {
          stream = sink;
          listening.complete();
        },
      );
      final map = controller();
      final held = <double?>[];
      final marker = Completer<void>();
      map.addListener(() {
        held.add(map.userPosition?.latitude);
        if (map.userPosition?.latitude == 50.002 && !marker.isCompleted) {
          marker.complete();
        }
      });

      await map.requestLocation();
      await listening.future.timeout(const Duration(seconds: 5));
      // Three steps of three metres north.
      stream.success(_position(50.001027, 30));
      stream.success(_position(50.001054, 30));
      stream.success(_position(50.001081, 30));
      // Far off, so that its arrival says the three before it were seen.
      stream.success(_position(50.002, 30));
      await marker.future.timeout(const Duration(seconds: 5));

      expect(held, isNot(contains(50.001027)));
      expect(held, isNot(contains(50.001081)));
      expect(held, containsAllInOrder([50.001054, 50.002]));
    },
  );

  // The filter is against a fresh fix only. The last known position can be
  // hours old, and a streamed fix beside it is still the first fresh one.
  test('a streamed fix beside the last known position replaces it', () async {
    mockGeolocator(
      onCurrent: () async =>
          throw PlatformException(code: 'ERROR', message: 'no receiver'),
      onListen: (sink) => sink.success(_position(50.00001, 30)),
    );
    final map = controller();
    final streamed = Completer<void>();
    map.addListener(() {
      if (map.hasFreshFix && !streamed.isCompleted) streamed.complete();
    });

    await map.requestLocation();
    await streamed.future.timeout(const Duration(seconds: 5));

    expect(map.userPosition?.latitude, 50.00001);
  });

  // The status turns granted before the wait for the current position, so a
  // second call - the map opening while the button is tapped, or two taps -
  // would otherwise start a second request beside the first.
  test('a request made while one is running joins it', () async {
    var asked = 0;
    final current = Completer<Object?>();
    mockGeolocator(
      onCurrent: () {
        asked++;
        return current.future;
      },
    );
    final map = controller();

    final first = map.requestLocation();
    await pumpEventQueue();
    expect(map.locationStatus, MapLocationStatus.granted);
    final second = map.requestLocation();
    var secondEnded = false;
    unawaited(second.then((_) => secondEnded = true));
    await pumpEventQueue();

    // Joining is waiting for the first: a second call that returned at once
    // would let the picker report an outcome while the first still waits.
    expect(secondEnded, isFalse);

    current.complete(_position(50.001, 30.002));
    await Future.wait([first, second]);

    expect(asked, 1);
  });

  // The other half of joining: once a request has ended, the next call is a
  // request of its own. Without that, the picker's button and the retry on
  // resume would join a finished request and never ask again.
  test('a request after one has ended asks again', () async {
    var asked = 0;
    mockGeolocator(
      onCurrent: () async {
        asked++;
        return _position(50.001, 30.002);
      },
    );
    final map = controller();

    await map.requestLocation();
    await map.requestLocation();

    expect(asked, 2);
  });

  // A request reads the last known position only while there is none. Read
  // again after a fix is in hand, it would move a following picker back to an
  // older place while the new request waits.
  test(
    'a later request keeps the fix it has over the last known one',
    () async {
      var asked = 0;
      final waiting = Completer<void>();
      final current = Completer<Object?>();
      mockGeolocator(
        onCurrent: () async {
          asked++;
          if (asked == 1) return _position(50.001, 30.002);
          waiting.complete();
          return current.future;
        },
      );
      final map = controller();
      await map.requestLocation();

      final again = map.requestLocation();
      await waiting.future;

      expect(map.userPosition?.latitude, 50.001);
      expect(map.hasFreshFix, isTrue);

      current.complete(_position(50.003, 30.006));
      await again;
    },
  );
}
