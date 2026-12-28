// Copying a pin's coordinates off the map: the message used to come whether or
// not the system took them. #224
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'clipboard_fakes.dart';
import 'map_fakes.dart';

void main() {
  useTempArchiveRoot('map_copy');

  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// Opens the map on a capture with a location and taps its coordinates.
  Future<void> copy(WidgetTester tester) async {
    final icon = find.byIcon(Icons.copy);
    await openMapOnPin(tester, shown: icon);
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
