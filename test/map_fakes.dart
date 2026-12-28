import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter_map/flutter_map.dart' show BuiltInMapCachingProvider;
import 'package:flutter_test/flutter_test.dart';

import 'archive_fakes.dart';

/// A Flipper with nothing on it, which takes an upload when a test lets it.
class MapFlipper with FlipperRpcFake, ArchiveRpcFake {
  @override
  List<Main> framesFor(Main request) => const [];

  @override
  Stream<Main> get notificationStream => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
