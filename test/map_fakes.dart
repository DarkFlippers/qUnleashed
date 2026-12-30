import 'dart:async';
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter_map/flutter_map.dart' show BuiltInMapCachingProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/pages/archive/map/page.dart';
import 'package:qunleashed/services/location/position_feed.dart';

import 'archive_fakes.dart';
import 'pump_fresh.dart';

/// A Flipper with nothing on it, which takes an upload when a test lets it.
class MapFlipper with FlipperRpcFake, ArchiveRpcFake {
  @override
  List<Main> framesFor(Main request) => const [];

  @override
  Stream<Main> get notificationStream => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Opens the map on a capture made at 50.45, 30.52, and waits for [shown] on
/// its panel. Needs `useTempArchiveRoot`.
Future<void> openMapOnPin(WidgetTester tester, {required Finder shown}) async {
  late final io.File capture;
  await tester.runAsync(() async {
    final storage = await freshArchiveStorage();
    final folder = storage.deviceDir(archiveTestDevice).path;
    capture = io.File(pathJoin([folder, 'subghz', 'gate.sub']))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'Filetype: Flipper SubGhz Key File\nLat: 50.45\nLon: 30.52\n',
      );
  });
  final flipper = MapFlipper();
  addTearDown(flipper.close);
  await pumpFresh(
    tester,
    home: FlipperMapPage(
      client: flipper,
      positions: PositionFeed(),
      focusPinPath: capture.path,
    ),
  );
  await runUntil(
    tester,
    () => shown.evaluate().isNotEmpty,
    reason: 'the pin should be open',
  );
}

/// Closes the map's tile cache, which holds a file open in the temp folder.
Future<void> closeTileCache(WidgetTester tester) async {
  var closed = false;
  unawaited(
    BuiltInMapCachingProvider.getOrCreateInstance().destroy().then(
      (_) => closed = true,
    ),
  );
  await runUntil(tester, () => closed, reason: 'the cache should close');
}
