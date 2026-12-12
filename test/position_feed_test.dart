// The app's one subscription to the platform's position stream (#649).
//
// Two things went wrong while the map and the Flipper's GPS feed each opened
// their own. Geolocator hands every caller the stream the first one opened,
// with its settings, so the map's distance filter left the Flipper with
// nothing while the phone stood still. And a reopen reached the platform only
// once every holder had let go, so neither could recover a stream Android had
// stopped when the window closed. These pin the feed that replaced them.
//
// Widget tests for the fake clock: the silence limit is a timer.
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:qunleashed/services/location/position_feed.dart';

import 'source_files.dart';

Position _at(double latitude) => Position(
  latitude: latitude,
  longitude: 30,
  timestamp: DateTime.utc(2026, 12, 12),
  accuracy: 5,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

/// Stands in for the platform: records each open, and the stream it gave.
class _Platform {
  final List<PositionDemand> opened = [];
  final List<StreamController<Position>> streams = [];
  int cancelled = 0;

  /// Set to hold every cancel until it completes.
  Completer<void>? hold;

  StreamController<Position> get live => streams.last;

  Stream<Position> open(PositionDemand demand) {
    opened.add(demand);
    final controller = StreamController<Position>(
      // Async so the future `cancel()` returns belongs to the test's zone. A
      // plain callback makes it Dart's shared completed future, which lives in
      // the root zone: awaited under the fake clock it never resumes, and the
      // feed's queue stalls behind it. The real platform stream has the same
      // shape, which is harmless where there is only one zone.
      onCancel: () async {
        cancelled++;
        await hold?.future;
      },
    );
    streams.add(controller);
    return controller.stream;
  }
}

const _second = Duration(seconds: 1);
const _quarter = Duration(milliseconds: 250);

void main() {
  late _Platform platform;

  setUp(() => platform = _Platform());

  PositionFeed feed({bool reopensWhenSilent = false}) =>
      PositionFeed(open: platform.open, reopensWhenSilent: reopensWhenSilent);

  testWidgets(
    'listeners share one platform stream, opened for the most demanding',
    (tester) async {
      final positions = feed();
      final map = <Position>[];
      final flipper = <Position>[];

      final mapSub = positions
          .watch(const PositionDemand(interval: Duration(seconds: 5)))
          .listen(map.add);
      await tester.pump();
      expect(platform.opened, [
        const PositionDemand(interval: Duration(seconds: 5)),
      ]);

      final flipperSub = positions
          .watch(const PositionDemand(interval: _quarter, background: true))
          .listen(flipper.add);
      await tester.pump();
      expect(
        platform.opened.last,
        const PositionDemand(interval: _quarter, background: true),
      );
      expect(platform.cancelled, 1, reason: 'reopened, not opened beside');

      platform.live.add(_at(50));
      await tester.pump();
      expect(map.single.latitude, 50);
      expect(flipper.single.latitude, 50);

      // Asking for no more than is open changes nothing.
      final third = positions
          .watch(const PositionDemand(interval: Duration(seconds: 10)))
          .listen((_) {});
      await tester.pump();
      expect(platform.opened, hasLength(2));

      await flipperSub.cancel();
      expect(
        platform.opened.last,
        const PositionDemand(interval: Duration(seconds: 5)),
        reason: 'relaxed to what is left once the demanding one goes',
      );

      await third.cancel();
      await mapSub.cancel();
      expect(platform.cancelled, 3);
      expect(platform.opened, hasLength(3), reason: 'nobody left to open for');
    },
  );

  testWidgets('the last listener to go closes the platform stream at once', (
    tester,
  ) async {
    final positions = feed();
    final sub = positions
        .watch(const PositionDemand(interval: _second))
        .listen((_) {});
    await tester.pump();

    unawaited(sub.cancel());
    expect(platform.cancelled, 1, reason: 'before anything else runs');
    await tester.pump();
  });

  testWidgets('a listener that goes while the stream is reopened is not '
      'opened for', (tester) async {
    final positions = feed();
    final relaxed = positions
        .watch(const PositionDemand(interval: Duration(seconds: 5)))
        .listen((_) {});
    final demanding = positions
        .watch(const PositionDemand(interval: _quarter))
        .listen((_) {});
    await tester.pump();
    expect(platform.opened, [const PositionDemand(interval: _quarter)]);

    // The demanding one goes: the stream is reopened for five seconds, and
    // the close of the old one waits on the platform.
    platform.hold = Completer<void>();
    unawaited(demanding.cancel());
    await tester.pump();
    // The last goes inside that wait.
    unawaited(relaxed.cancel());
    platform.hold!.complete();
    await tester.pump();

    expect(platform.opened, [
      const PositionDemand(interval: _quarter),
    ], reason: 'nobody was left to open it for');
  });

  testWidgets(
    'a stream that falls silent after a fix is reopened, once per silence',
    (tester) async {
      final positions = feed(reopensWhenSilent: true);
      final got = <Position>[];
      final sub = positions
          .watch(const PositionDemand(interval: _second))
          .listen(got.add);
      await tester.pump();

      platform.live.add(_at(50));
      await tester.pump(const Duration(seconds: 4));
      expect(platform.opened, hasLength(1));

      await tester.pump(_second);
      expect(platform.opened, [
        const PositionDemand(interval: _second),
        const PositionDemand(interval: _second),
      ]);
      expect(platform.cancelled, 1);

      // Nothing since the reopen: a stream that cannot find the phone is not
      // torn down every five seconds for it.
      await tester.pump(const Duration(seconds: 60));
      expect(platform.opened, hasLength(2));

      platform.live.add(_at(51));
      await tester.pump(const Duration(seconds: 5));
      expect(platform.opened, hasLength(3));
      expect(got.map((p) => p.latitude), [50, 51]);

      await sub.cancel();
    },
  );

  testWidgets(
    'away from the screen, a quiet stream nobody needs there is reopened when '
    'the app comes back',
    (tester) async {
      final positions = feed(reopensWhenSilent: true);
      final sub = positions
          .watch(const PositionDemand(interval: _second))
          .listen((_) {});
      await tester.pump();

      // Android holds updates back from an app nobody sees: a silence then
      // is not a stop, and nothing is reopened while it lasts.
      platform.live.add(_at(50));
      positions.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 60));
      expect(platform.opened, hasLength(1));

      positions.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      expect(platform.opened, hasLength(2));
      expect(platform.cancelled, 1);

      // A fix that comes while away shows the stream was only held back.
      platform.live.add(_at(51));
      positions.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 60));
      platform.live.add(_at(52));
      await tester.pump();
      positions.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      expect(platform.opened, hasLength(2));

      await sub.cancel();
    },
  );

  testWidgets(
    'a listener that wants fixes in the background keeps a quiet stream '
    'watched there',
    (tester) async {
      // The Flipper's GPS feed, which runs under the location foreground
      // service: there a silence is a stop, whether the app is seen or not.
      final positions = feed(reopensWhenSilent: true);
      final sub = positions
          .watch(const PositionDemand(interval: _second, background: true))
          .listen((_) {});
      await tester.pump();

      positions.didChangeAppLifecycleState(AppLifecycleState.paused);
      platform.live.add(_at(50));
      await tester.pump(const Duration(seconds: 5));
      expect(platform.opened, hasLength(2));

      await sub.cancel();
    },
  );

  testWidgets('a fix that keeps coming keeps the stream open', (tester) async {
    final positions = feed(reopensWhenSilent: true);
    final sub = positions
        .watch(const PositionDemand(interval: _second))
        .listen((_) {});
    await tester.pump();

    for (var i = 0; i < 30; i++) {
      platform.live.add(_at(50));
      await tester.pump(const Duration(seconds: 4));
    }
    expect(platform.opened, hasLength(1));

    await sub.cancel();
  });

  testWidgets('before its first fix, a quiet stream is left alone', (
    tester,
  ) async {
    // A cold start can take a minute to find the first fix.
    final positions = feed(reopensWhenSilent: true);
    final sub = positions
        .watch(const PositionDemand(interval: _second))
        .listen((_) {});
    await tester.pump();

    await tester.pump(const Duration(seconds: 60));
    expect(platform.opened, hasLength(1));

    await sub.cancel();
  });

  testWidgets(
    'where updates come with movement, a quiet stream is never reopened',
    (tester) async {
      final positions = feed();
      final sub = positions
          .watch(const PositionDemand(interval: _second))
          .listen((_) {});
      await tester.pump();

      platform.live.add(_at(50));
      await tester.pump(const Duration(seconds: 60));
      expect(platform.opened, hasLength(1));

      await sub.cancel();
    },
  );

  testWidgets('an error reaches every listener and the stream stays open', (
    tester,
  ) async {
    final positions = feed();
    final errors = <Object>[];
    final first = positions
        .watch(const PositionDemand(interval: _second))
        .listen((_) {}, onError: errors.add);
    final second = positions
        .watch(const PositionDemand(interval: _second))
        .listen((_) {}, onError: errors.add);
    await tester.pump();

    platform.live.addError(const LocationServiceDisabledException());
    await tester.pump();
    expect(errors, hasLength(2));
    expect(platform.cancelled, 0);

    await first.cancel();
    await second.cancel();
  });

  test('the silence limit is five intervals, and never under five seconds', () {
    expect(PositionFeed.silenceLimit(_quarter), const Duration(seconds: 5));
    expect(PositionFeed.silenceLimit(_second), const Duration(seconds: 5));
    expect(
      PositionFeed.silenceLimit(const Duration(seconds: 5)),
      const Duration(seconds: 25),
    );
  });

  // The feed works only while it is the platform stream's one subscriber: a
  // second caller would share whichever settings came first again, and hold
  // the stream open through every reopen. A second feed is a second caller.
  test('nothing else in lib/ opens a position stream, or builds a feed', () {
    final callers = <String>[];
    final builders = <String>[];
    for (final path in dartFilesUnderLib()) {
      final source = File(path).readAsStringSync();
      if (source.contains('getPositionStream(')) callers.add(path);
      if (path != 'lib/services/location/position_feed.dart' &&
          RegExp(r'\bPositionFeed\(').hasMatch(source)) {
        builders.add(path);
      }
    }
    expect(callers, ['lib/services/location/position_feed.dart']);
    expect(builders, ['lib/main.dart']);
  });
}
