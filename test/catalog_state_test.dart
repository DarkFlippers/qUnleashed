import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/data/catalog_state.dart';
import 'package:qunleashed/pages/apps/data/models/card.dart';
import 'package:qunleashed/pages/apps/data/models/manifest.dart';

/// What an app is offered as, given the one on the Flipper.
///
/// The same version is an update only when the build on offer fits the firmware
/// better: a pack built for an API ahead of the firmware offered every app
/// again right after its install.
void main() {
  CatalogAppState state({
    required String installed,
    required String? offered,
    String version = 'v1',
    (int, int)? firmware = (88, 39),
    bool ignoreSdkMismatch = false,
  }) => catalogAppState(
    card: AppCard(
      id: 'app',
      alias: 'app',
      categoryId: '',
      author: '',
      createdAt: 0,
      updatedAt: 0,
      currentVersion: AppCurrentVersion(
        id: version,
        name: 'App',
        version: '1.0',
        shortDescription: '',
        iconUri: '',
        screenshots: const [],
        currentBuild: offered == null
            ? null
            : AppBuild(
                id: 'build',
                sdk: AppSdk(
                  id: '',
                  name: '',
                  target: 'f7',
                  api: offered,
                  isLatestRelease: false,
                ),
              ),
      ),
    ),
    manifest: AppManifest(
      uid: 'app',
      versionUid: 'v1',
      fullName: 'App',
      path: '/ext/apps/Tools/app.fap',
      iconBase64: '',
      sdkApi: installed,
      devCatalog: false,
    ),
    targetSdk: firmware,
    ignoreSdkMismatch: ignoreSdkMismatch,
  );

  group('the same version', () {
    // All-the-plugins for 88.42 on a firmware with 88.39.
    test('is no update when it is the build installed', () {
      expect(state(installed: '88.42', offered: '88.42'), CatalogAppState.open);
    });

    test('is an update when only the build on offer fits', () {
      expect(state(installed: '87.1', offered: '88.2'), CatalogAppState.update);
      expect(
        state(installed: '88.42', offered: '88.2'),
        CatalogAppState.update,
      );
    });

    // The firmware refuses 87.1 and loads 88.42.
    test('is an update when the build on offer at least loads', () {
      expect(
        state(installed: '87.1', offered: '88.42'),
        CatalogAppState.update,
      );
    });

    test('is no update when neither build loads', () {
      expect(state(installed: '87.1', offered: '86.0'), CatalogAppState.open);
      expect(state(installed: '87.1', offered: '89.0'), CatalogAppState.open);
    });

    test('is no update when both builds fit', () {
      expect(state(installed: '88.2', offered: '88.39'), CatalogAppState.open);
      expect(state(installed: '88.39', offered: '88.2'), CatalogAppState.open);
    });

    test('is no update when it fits worse', () {
      expect(state(installed: '88.2', offered: '88.42'), CatalogAppState.open);
    });

    test('is no update when nobody knows what either was built for', () {
      expect(state(installed: '87.1', offered: null), CatalogAppState.open);
      expect(state(installed: '', offered: '88.2'), CatalogAppState.open);
      expect(
        state(installed: '87.1', offered: '88.2', firmware: null),
        CatalogAppState.open,
      );
    });

    test('is no update where the catalog has no build for the firmware', () {
      expect(
        state(installed: '87.1', offered: '88.2', ignoreSdkMismatch: true),
        CatalogAppState.open,
      );
    });
  });

  test('another version is an update whatever it was built for', () {
    expect(
      state(installed: '88.42', offered: '88.42', version: 'v2'),
      CatalogAppState.update,
    );
  });
}
