// What counts as a fix in hand for the location picker's button (#620).
//
// The platform's last known position lands first and can be hours old. Had it
// counted, a request that ended without a fix - a GNSS lock that does not come
// indoors - would leave the button jumping to that position without asking
// again, and Save would write it. `hasFreshFix` is what the button reads, so
// each place a position comes from is pinned below.
//
// Driven through the geolocator channel, as `gps_readiness_test.dart` is: no
// plugin is registered under `flutter test`, so the method channel
// implementation stands and the controller's own calls reach these mocks.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/map/controller.dart';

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

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockStreamHandler(updates, null);
  });

  MapToolController controller() {
    final controller = MapToolController(client: _NoFlipper());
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

  // The indoor case: permission granted, the service on, and no fix. The
  // status reads granted, which is why the button cannot go by it alone.
  test('a request that ends without a fix leaves no fresh fix', () async {
    mockGeolocator(
      onCurrent: () async =>
          throw PlatformException(code: 'TIMEOUT', message: 'no fix'),
    );
    final map = controller();

    await map.requestLocation();

    expect(map.locationStatus, MapLocationStatus.granted);
    expect(map.userPosition?.latitude, 50);
    expect(map.hasFreshFix, isFalse);
  });

  test('a fix the stream delivers later is fresh', () async {
    mockGeolocator(
      onCurrent: () async =>
          throw PlatformException(code: 'TIMEOUT', message: 'no fix'),
      onListen: (sink) => sink.success(_position(50.002, 30.004)),
    );
    final map = controller();

    await map.requestLocation();
    await pumpEventQueue();

    expect(map.userPosition?.latitude, 50.002);
    expect(map.hasFreshFix, isTrue);
  });
}
