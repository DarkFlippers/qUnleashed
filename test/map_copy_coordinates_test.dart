// Copying a pin's coordinates off the map: the message used to come whether or
// not the system took them. #224
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/pages/archive/map/page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/location/position_feed.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'clipboard_fakes.dart';
import 'map_fakes.dart';
import 'pump_fresh.dart';

void main() {
  useTempArchiveRoot('map_copy');

  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// Opens the map on a capture with a location and taps its coordinates.
  Future<void> copy(WidgetTester tester) async {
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
    final icon = find.byIcon(Icons.copy);
    await runUntil(
      tester,
      () => icon.evaluate().isNotEmpty,
      reason: 'the pin should be open',
    );
    await tester.tap(icon);
    await tester.pump();
    await tester.pump();
  }

  testWidgets('says they are copied once they are', (tester) async {
    final copied = mockClipboard(tester);
    await copy(tester);

    expect(copied.single, contains('50.45'));
    expect(find.text(l10nGlobal.mapCoordinatesCopied), findsOneWidget);
    await closeTileCache(tester);
  });

  testWidgets('says why when they are not', (tester) async {
    mockClipboard(
      tester,
      refuse: PlatformException(code: 'error', message: 'busy'),
    );
    await copy(tester);

    expect(find.text(l10nGlobal.mapCoordinatesCopied), findsNothing);
    expect(find.text(l10nGlobal.commonCopyFailed('busy')), findsOneWidget);
    await closeTileCache(tester);
  });
}
