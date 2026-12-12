// What the Flipper is sent while it streams the phone's location (#649).
//
// The pump repeats the last fix every two seconds when no new one comes,
// because the firmware's example GPS app gives up on a stream that is quiet
// for five.
// That is right where the platform reports movement and a quiet stream means
// the phone stood still. On Android it reports at a fixed rate, so a quiet
// stream has stopped, and the repeat told the Flipper the phone was still
// where it had been. There it stops once the fix is older than its lifetime.
//
// Driven through the responder, the way the Flipper drives it: a stream start
// request on the notification stream, location frames out through sendRpc.
// Widget tests for the fake clock.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:qunleashed/services/location/position_feed.dart';
import 'package:qunleashed/services/rpc/gps/geolocator_gps_provider.dart';
import 'package:qunleashed/services/rpc/gps/gps_responder.dart';

class _Flipper implements FlipperClient {
  // Single-subscription with an async onCancel, here and below, so that
  // `detach()` can be awaited under the fake clock: a broadcast or empty
  // stream's `cancel()` returns Dart's shared completed future, which lives in
  // the root zone and never resumes there.
  final StreamController<Main> notifications = StreamController<Main>(
    onCancel: () async {},
  );
  final StreamController<FlipperConnectionState> connection =
      StreamController<FlipperConnectionState>(onCancel: () async {});
  final List<Location> sent = [];

  @override
  Stream<Main> get notificationStream => notifications.stream;

  @override
  Stream<FlipperConnectionState> get connectionStream => connection.stream;

  @override
  FlipperSessionBinding bindCurrentSession() =>
      const FlipperSessionBinding.unbound();

  @override
  Future<void> sendRpc(
    Main message, {
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    Duration sendTimeout = const Duration(seconds: 30),
  }) async {
    if (message.hasGpsLocation()) sent.add(message.gpsLocation);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Provider implements GpsLocationProvider {
  _Provider({this.lifetime});

  final Duration? lifetime;
  // Async onCancel for the reason `position_feed_test.dart`'s platform gives:
  // the pump awaits the cancel, under the fake clock.
  final StreamController<GpsFix> fixes = StreamController<GpsFix>(
    onCancel: () async {},
  );

  @override
  Future<GpsReadiness> ensureReady() async => GpsReadiness.ready;

  @override
  Stream<GpsFix> watch(int frequencyHz) => fixes.stream;

  @override
  Future<GpsFix?> current() async => null;

  @override
  Duration? fixLifetime(int frequencyHz) => lifetime;
}

GpsFix _at(double latitude) => GpsFix(latitude: latitude, longitude: 30);

void main() {
  late _Flipper flipper;
  late FlipperGpsResponder responder;

  Future<_Provider> streaming(
    WidgetTester tester, {
    Duration? lifetime,
    int hz = 1,
  }) async {
    flipper = _Flipper();
    final provider = _Provider(lifetime: lifetime);
    responder = FlipperGpsResponder(flipper, provider)..attach();
    flipper.notifications.add(
      Main(gpsStreamStartRequest: StreamStartRequest(frequency: hz)),
    );
    await tester.pump();
    return provider;
  }

  List<double> sentLatitudes() =>
      flipper.sent.map((l) => l.latitude / 1e7).toList();

  testWidgets(
    'where a quiet stream means the phone stood still, the fix is repeated '
    'for as long as it lasts',
    (tester) async {
      final provider = await streaming(tester);

      provider.fixes.add(_at(50));
      await tester.pump();
      expect(sentLatitudes(), [50]);

      await tester.pump(const Duration(seconds: 2));
      expect(sentLatitudes(), [50, 50]);

      await tester.pump(const Duration(seconds: 60));
      expect(flipper.sent.length, greaterThan(30));
      await responder.detach();
    },
  );

  testWidgets(
    'where a quiet stream has stopped, the fix stops being repeated once it '
    'is past its lifetime',
    (tester) async {
      final provider = await streaming(
        tester,
        lifetime: const Duration(seconds: 5),
      );

      provider.fixes.add(_at(50));
      await tester.pump();
      // Repeated at two and four seconds, while it is younger than five.
      await tester.pump(const Duration(seconds: 4));
      expect(sentLatitudes(), [50, 50, 50]);

      await tester.pump(const Duration(seconds: 60));
      expect(sentLatitudes(), [50, 50, 50]);

      // A new fix is sent, and repeated again.
      provider.fixes.add(_at(51));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(sentLatitudes(), [50, 50, 50, 51, 51]);
      await responder.detach();
    },
  );

  testWidgets(
    'a fix that keeps coming is never cut off by the lifetime of the first',
    (tester) async {
      // Four seconds against three between fixes: each fix's lifetime runs a
      // second past the next one, so the repeat of that next one is where a
      // lifetime left running from the first would cut it off.
      final provider = await streaming(
        tester,
        lifetime: const Duration(seconds: 4),
      );

      for (var i = 0; i < 10; i++) {
        provider.fixes.add(_at(50));
        await tester.pump(const Duration(seconds: 3));
      }
      // Each fix is sent when it comes and repeated once two seconds later.
      expect(flipper.sent, hasLength(20));
      await responder.detach();
    },
  );

  testWidgets('fixes go no faster than the frequency asked for, and only the '
      'latest goes', (tester) async {
    final provider = await streaming(tester);

    provider.fixes.add(_at(50));
    await tester.pump();
    provider.fixes.add(_at(51));
    provider.fixes.add(_at(52));
    await tester.pump(const Duration(milliseconds: 500));
    expect(sentLatitudes(), [50]);

    await tester.pump(const Duration(milliseconds: 500));
    expect(sentLatitudes(), [50, 52]);
    await responder.detach();
  });

  testWidgets('a stop request ends the repeats', (tester) async {
    final provider = await streaming(tester);
    provider.fixes.add(_at(50));
    await tester.pump();

    flipper.notifications.add(Main(gpsStreamStopRequest: StreamStopRequest()));
    await tester.pump();
    final sent = flipper.sent.length;
    await tester.pump(const Duration(seconds: 10));
    expect(flipper.sent, hasLength(sent));
    await responder.detach();
  });

  // The Flipper's feed asks for the rate the Flipper asked for, and for fixes
  // in the background: on iOS that keeps them coming with the phone in a
  // pocket, and on Android it keeps a quiet stream watched there.
  test('the GPS feed asks for its rate, in the background too', () async {
    final opened = <PositionDemand>[];
    final provider = GeolocatorGpsProvider(
      positions: PositionFeed(
        open: (demand) {
          opened.add(demand);
          return StreamController<Position>().stream;
        },
      ),
    );

    final sub = provider.watch(4).listen((_) {});
    await pumpEventQueue();
    expect(opened, [
      const PositionDemand(
        interval: Duration(milliseconds: 250),
        background: true,
      ),
    ]);
    await sub.cancel();
  });

  // The lifetime comes from the feed: a fix lasts as long as the feed lets a
  // stream go quiet before reopening it, and only where it reopens one.
  test(
    'a fix lasts until the feed would reopen a quiet stream, there only',
    () {
      final android = GeolocatorGpsProvider(
        positions: PositionFeed(reopensWhenSilent: true),
      );
      expect(android.fixLifetime(4), const Duration(seconds: 5));
      expect(
        GeolocatorGpsProvider(positions: PositionFeed(reopensWhenSilent: false))
            .fixLifetime(4),
        isNull,
      );
    },
  );
}
