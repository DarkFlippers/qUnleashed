// A catalog app that does not build is logged once. #357
//
// The build logs its own failure, so the install that asked for it must not
// log it again: that was a second report in Sentry.
import 'package:dartufbt/dartufbt.dart';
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
import 'package:qunleashed/services/assembler/build_service.dart';

import 'archive_fakes.dart';
import 'kept_lines.dart';

class _Flipper with FlipperRpcFake {
  @override
  bool get isConnected => true;

  @override
  DeviceToken get deviceToken => DeviceToken.fixed(current: true);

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

/// The catalog, with a build that fails as [failure].
class _FailingBuild extends CatalogBinarySource {
  _FailingBuild(this.failure, {required super.api, required super.catalog});

  final Object failure;

  @override
  Future<List<int>> fetch(
    AppCard card, {
    required AppCurrentVersion version,
    required BinaryProgress onProgress,
    required bool Function() isCancelled,
  }) async => throw failure;
}

void main() {
  setUp(recordKeptLines);

  /// What the install that ends in [failure] logged.
  Future<List<String>> keptBy(WidgetTester tester, Object failure) async {
    final client = _Flipper();
    final api = AppsCatalogApi();
    final catalog = CatalogContext(client: client, api: api);
    final engine = InstallEngine(
      client: client,
      api: api,
      manifests: ManifestRegistry(client: client),
      catalog: catalog,
      sources: AppSourceRegistry(
        catalog: _FailingBuild(failure, api: api, catalog: catalog),
        atp: AtpBinarySource(AtpSource.instance),
      ),
      onInstalled: ({
        required String alias,
        required String devicePath,
        required List<int> fapBytes,
      }) async {},
    );
    addTearDown(engine.dispose);

    final done = engine.installOrUpdate(
      const AppCard(
        id: 'uid',
        alias: 'tool',
        categoryId: '',
        author: '',
        createdAt: 0,
        updatedAt: 0,
        currentVersion: AppCurrentVersion(
          id: 'version',
          name: 'Tool',
          version: '1.0',
          shortDescription: '',
          iconUri: '',
          screenshots: [],
          currentBuild: AppBuild(id: 'build'),
        ),
      ),
      category: const AppCategory(id: 'tools', name: 'Tools', color: ''),
    );
    // The failed app stays on screen for a moment.
    await tester.pump(const Duration(seconds: 10));
    expect(await done, isFalse, reason: 'premise: it did not install');
    return keptAbout('[InstallEngine]');
  }

  testWidgets('one the build logged is not logged again', (tester) async {
    expect(
      await keptBy(
        tester,
        const AssemblerBuildFailedException(
          'gcc failed with exit code 1',
          failure: FapBuildException('gcc failed with exit code 1'),
        ),
      ),
      isEmpty,
    );
  });

  // Nothing else logs these: a bundle with no manifest, and what the build
  // server or a download throws.
  for (final failure in [
    const AssemblerBuildFailedException('no manifest in the bundle'),
    StateError('the server is gone'),
  ]) {
    testWidgets('"$failure" is logged here', (tester) async {
      expect((await keptBy(tester, failure)).single, contains('$failure'));
    });
  }
}
