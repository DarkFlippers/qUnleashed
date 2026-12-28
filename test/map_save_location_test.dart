import 'dart:async';
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' show BuiltInMapCachingProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/models/pin.dart';
import 'package:qunleashed/pages/archive/map/page.dart';
import 'package:qunleashed/services/location/position_feed.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'pump_until.dart';

/// A Flipper that takes the upload when a test lets it.
class _SlowFlipper with FlipperRpcFake, ArchiveRpcFake {
  @override
  List<Main> framesFor(Main request) => const [];

  @override
  Stream<Main> get notificationStream => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The map opened to pick a file's location. Save uploads the whole file, and
/// the map closes once that is done.
void main() {
  final root = useTempArchiveRoot('map_save');

  late _SlowFlipper flipper;
  late io.File capture;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    flipper = _SlowFlipper()..writeGate = Completer();
    addTearDown(flipper.close);
    capture = io.File('${root.path}/gate.sub')
      ..writeAsStringSync('Filetype: Flipper SubGhz Key File\n');
  });

  NavigatorState navigator(WidgetTester tester) =>
      tester.state<NavigatorState>(find.byType(Navigator));

  Future<void> open(WidgetTester tester, Widget page) async {
    unawaited(
      navigator(tester).push(MaterialPageRoute<void>(builder: (_) => page)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  /// Opens the map and taps Save. The upload has started by the end of it.
  Future<void> save(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: const Scaffold(body: Text('archive')),
      ),
    );
    await open(
      tester,
      FlipperMapPage(
        client: flipper,
        positions: PositionFeed(),
        pickLocationFor: MapPickTarget(
          localPath: capture.path,
          remotePath: '/ext/subghz/gate.sub',
          displayName: 'gate',
        ),
      ),
    );
    // The hint about dragging the map is over the button for three seconds.
    await runTurns(tester, turns: 8, frame: const Duration(seconds: 1));
    await tester.tap(find.byIcon(Icons.check));
    await runUntil(
      tester,
      () => flipper.writeStarted,
      reason: 'the upload should start',
    );
  }

  /// Lets the upload end, and gives the map the time to close.
  Future<void> uploaded(WidgetTester tester) async {
    flipper.writeGate!.complete();
    await runTurns(tester, turns: 60);
    expect(capture.readAsStringSync(), contains('Lat: '));
  }

  /// The map's tile cache holds a file open in the temp folder.
  Future<void> closeTileCache(WidgetTester tester) async {
    var closed = false;
    unawaited(
      BuiltInMapCachingProvider.getOrCreateInstance().destroy().then(
        (_) => closed = true,
      ),
    );
    await runUntil(tester, () => closed, reason: 'the cache should close');
  }

  testWidgets('closes once the location is saved', (tester) async {
    await save(tester);
    expect(find.byType(FlipperMapPage), findsOneWidget);

    await uploaded(tester);
    expect(find.byType(FlipperMapPage), findsNothing);
    expect(find.text('archive'), findsOneWidget);
    await closeTileCache(tester);
  });

  testWidgets('leaves a file alone that was opened over it meanwhile', (
    tester,
  ) async {
    await save(tester);
    await open(tester, const Scaffold(body: TextField()));
    await tester.enterText(find.byType(TextField), 'typed');

    await uploaded(tester);
    expect(find.text('typed'), findsOneWidget);

    navigator(tester).pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('archive'), findsOneWidget);
    await closeTileCache(tester);
  });
}
