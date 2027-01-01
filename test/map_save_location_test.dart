import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/models/pin.dart';
import 'package:qunleashed/pages/archive/map/page.dart';
import 'package:qunleashed/services/location/position_feed.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'map_fakes.dart';
import 'open_above.dart';
import 'pump_fresh.dart';
import 'pump_until.dart';

/// The map opened to pick a file's location. Save uploads the whole file, and
/// the map closes once that is done.
void main() {
  final root = useTempArchiveRoot('map_save');

  late MapFlipper flipper;
  late io.File capture;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    flipper = MapFlipper()..writeGate = Completer();
    addTearDown(flipper.close);
    capture = io.File('${root.path}/gate.sub')
      ..writeAsStringSync('Filetype: Flipper SubGhz Key File\n');
  });

  /// Opens the map and taps Save. The upload has started by the end of it.
  Future<void> save(WidgetTester tester) async {
    await pumpFresh(tester, home: const Scaffold(body: Text('archive')));
    await openAbove(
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

  /// Lets the upload end, after which the map closes.
  Future<void> uploaded(WidgetTester tester) async {
    flipper.writeGate!.complete();
    await runUntil(
      tester,
      () => find.byType(FlipperMapPage, skipOffstage: false).evaluate().isEmpty,
      reason: 'the map should close',
      frame: const Duration(milliseconds: 20),
    );
    expect(capture.readAsStringSync(), contains('Lat: '));
  }

  testWidgets('closes once the location is saved', (tester) async {
    await save(tester);
    expect(find.byType(FlipperMapPage), findsOneWidget);

    await uploaded(tester);
    expect(find.text('archive'), findsOneWidget);
    await closeTileCache(tester);
  });

  testWidgets('leaves a file alone that was opened over it meanwhile', (
    tester,
  ) async {
    await save(tester);
    await openFileAbove(tester);

    await uploaded(tester);
    expect(find.text('typed'), findsOneWidget);

    await closeTop(tester);
    expect(find.text('archive'), findsOneWidget);
    await closeTileCache(tester);
  });
}
