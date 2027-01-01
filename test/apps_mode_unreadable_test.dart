import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/catalog_context.dart';
import 'package:qunleashed/pages/apps/data/catalog_mode.dart';

import 'fake_app_client.dart';
import 'kept_lines.dart';
import 'unopenable_prefs.dart';

void main() {
  // It used to end the resolution that waits for it, and Settings -> Apps
  // dropped the failure. #224
  test('a catalog mode that cannot be read is the automatic one', () async {
    recordKeptLines();
    useUnopenablePrefs();
    final client = FakeAppClient();
    addTearDown(client.close);
    final catalog = CatalogContext(client: client, api: AppsCatalogApi());

    await catalog.loadPreference();

    expect(catalog.preference, CatalogModePreference.auto);
    expect(keptLines.single, contains('the catalog mode is unreadable'));
  });
}
