// The map's way to the system settings, for a location that is refused for good
// or switched off, when the system will not open them.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'map_fakes.dart';

/// `LocationPermission.deniedForever` and `.always`, as the plugin sends them.
const _refusedForGood = 1;
const _allowed = 3;

void main() {
  useTempArchiveRoot('map_location_settings');

  setUp(() => SharedPreferences.setMockInitialValues({}));

  // The tap used to do nothing that anybody could see. #224
  for (final (what, permission, said) in [
    (
      'refused for good',
      _refusedForGood,
      l10nGlobal.permissionSettingsOpenFailed,
    ),
    ('switched off', _allowed, l10nGlobal.mapLocationDisabled),
  ]) {
    testWidgets('a location $what: says so when they do not open', (
      tester,
    ) async {
      const channel = MethodChannel('flutter.baseflow.com/geolocator');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'checkPermission' => permission,
          'getLastKnownPosition' => null,
          'isLocationServiceEnabled' => false,
          _ => throw PlatformException(code: 'refused'),
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final settings = find.text(l10nGlobal.mapSettingsEntry);
      await openMapOnPin(tester, shown: settings);

      await tester.tap(settings);
      await settle(tester);

      expect(find.text(said), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      await closeTileCache(tester);
    });
  }
}
