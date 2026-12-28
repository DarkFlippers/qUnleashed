// An `InstallEngine` over a Flipper and a catalog that are not there, for the
// tests that install from the catalog.
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/apps/data/atp/atp_source.dart';
import 'package:qunleashed/pages/apps/data/binary_sources.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/catalog_context.dart';
import 'package:qunleashed/pages/apps/data/install_engine.dart';
import 'package:qunleashed/pages/apps/data/manifest_registry.dart';
import 'package:qunleashed/pages/apps/data/models/card.dart';
import 'package:qunleashed/pages/apps/data/models/category.dart';
import 'package:qunleashed/pages/apps/data/models/manifest.dart';

import 'archive_fakes.dart';

/// A Flipper that takes every file and answers nothing about it.
class InstallFlipper with FlipperRpcFake {
  bool ready = true;

  /// Whether the Flipper an install starts on is still there when it ends.
  bool same = true;

  @override
  bool get isConnected => ready;

  @override
  bool get isRpcReady => ready;

  @override
  DeviceToken get deviceToken => DeviceToken.fixed(current: same);

  @override
  Future<String> awaitName() async => archiveTestDevice;

  @override
  Future<Map<String, String>> awaitDeviceInfo() async => const {
    'hardware_target': '7',
    'firmware_api_major': '87',
    'firmware_api_minor': '1',
  };

  @override
  List<Main> framesFor(Main request) => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Catalog extends CatalogBinarySource {
  _Catalog(this.during, {required super.api, required super.catalog});

  final void Function(String alias) during;

  @override
  Future<List<int>> fetch(
    AppCard card, {
    required AppCurrentVersion version,
    required BinaryProgress onProgress,
    required bool Function() isCancelled,
  }) async {
    during(card.alias);
    return [1, 2, 3];
  }
}

/// What the Flipper holds about [app], installed from All-the-plugins unless
/// [uid] says otherwise.
Main packManifest(
  String app, {
  String? uid,
  String build = 'old',
  String api = '86.0',
}) => contentsOf(
  AppManifest(
    uid: uid ?? '$kAtpUidPrefix$app',
    versionUid: build,
    fullName: 'The $app app',
    path: '/ext/apps/Tools/$app.fap',
    iconBase64: '',
    sdkApi: api,
    devCatalog: false,
  ).encode(),
);

/// The engine, disposed of when the test ends. [during] is called while an app
/// is downloaded, and fails the download by throwing.
///
/// An install that gets past its download looks for the app's icon under the
/// user's documents, which creates the folder, and one that goes through saves
/// the manifest cache there. Neither is awaited: a test that lets one get that
/// far moves that folder for the whole file, or it writes to the developer's
/// own.
InstallEngine installEngine(
  FlipperClient client, {
  required void Function(String alias) during,
}) {
  final api = AppsCatalogApi();
  final catalog = CatalogContext(client: client, api: api);
  final engine = InstallEngine(
    client: client,
    api: api,
    manifests: ManifestRegistry(client: client),
    catalog: catalog,
    sources: AppSourceRegistry(
      catalog: _Catalog(during, api: api, catalog: catalog),
      atp: AtpBinarySource(AtpSource.instance),
    ),
    onInstalled: ({
      required String alias,
      required String devicePath,
      required List<int> fapBytes,
    }) async {},
  );
  addTearDown(engine.dispose);
  return engine;
}

/// Installs the catalog's app [alias].
Future<bool> installApp(InstallEngine engine, String alias) =>
    engine.installOrUpdate(
      AppCard(
        id: 'uid-$alias',
        alias: alias,
        categoryId: '',
        author: '',
        createdAt: 0,
        updatedAt: 0,
        currentVersion: AppCurrentVersion(
          id: 'version-$alias',
          name: alias,
          version: '1.0',
          shortDescription: '',
          iconUri: '',
          screenshots: const [],
          currentBuild: const AppBuild(id: 'build'),
        ),
      ),
      category: const AppCategory(id: 'tools', name: 'Tools', color: ''),
    );
