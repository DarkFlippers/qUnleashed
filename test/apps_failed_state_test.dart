import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/pages/apps/data/atp/atp_source.dart';
import 'package:qunleashed/pages/apps/data/binary_sources.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/catalog_context.dart';
import 'package:qunleashed/pages/apps/data/catalog_mode.dart';
import 'package:qunleashed/pages/apps/data/install_engine.dart';
import 'package:qunleashed/pages/apps/data/manifest_registry.dart';
import 'package:qunleashed/pages/apps/data/update_registry.dart';
import 'package:qunleashed/services/storage/paths.dart';

import 'archive_fakes.dart' show listingOf, tag;
import 'install_engine_fakes.dart' show packManifest;
import 'kept_lines.dart';

/// Telling "nothing to show" apart from "could not look".
///
/// Every one of these lists renders the same empty screen for both, because
/// the only state they carried was loading/loaded and a count. A Flipper
/// nobody could read reads as a Flipper with no apps on it; a release nobody
/// could fetch reads as a release with nothing in it; an update check that
/// never finished reads as being up to date. #112.
class _RefusingFlipper implements FlipperClient {
  /// Raised instead of answering, when set.
  Object? refuses;

  /// The same for what is on the card alone.
  Object? refusesStorage;

  /// The same for the files on it, which it still lists.
  Object? refusesFiles;

  /// The apps from All-the-plugins that are installed.
  List<String> packApps = const [];

  @override
  bool get isConnected => true;

  @override
  bool get isRpcReady => true;

  @override
  FlipperMode get mode => FlipperMode.rpc;

  @override
  bool isLinkDropError(Object e) => false;

  /// What the next one to ask is told, first come first served: whether the
  /// Flipper it asks for is still the one that is there. Yes, once these are
  /// gone.
  final List<bool> tokens = [];

  @override
  DeviceToken get deviceToken =>
      DeviceToken.fixed(current: tokens.isEmpty || tokens.removeAt(0));

  int listings = 0;

  @override
  String? getName() => 'TestFlipper';

  @override
  Future<String> awaitName() async => 'TestFlipper';

  /// The update check asks for the firmware target before anything else, and
  /// a Flipper that will not answer that is the plainest way to fail one.
  @override
  Future<Map<String, String>> awaitDeviceInfo() async {
    if (refuses != null) throw refuses!;
    return const {
      'hardware_target': '7',
      'firmware_api_major': '86',
      'firmware_api_minor': '0',
    };
  }

  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) => body();

  List<Main> _framesFor(Main request) {
    if (refuses ?? refusesStorage case final refusal?) throw refusal;
    if (request.hasStorageListRequest()) {
      listings++;
      return [
        listingOf({
          kManifestsRoot: [for (final app in packApps) tag('$app.fim')],
        }, request.storageListRequest.path),
      ];
    }
    if (request.hasStorageReadRequest()) {
      if (refusesFiles != null) throw refusesFiles!;
      final name = request.storageReadRequest.path.split('/').last;
      return [packManifest(name.substring(0, name.length - 4))];
    }
    return const [];
  }

  @override
  Future<List<Main>> callRpcFrames(
    Main request, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    void Function()? onSent,
    bool retainFrames = true,
    bool interleavable = false,
    bool pipelined = true,
  }) async {
    final frames = _framesFor(request);
    for (final frame in frames) {
      onFrame?.call(frame);
    }
    return frames;
  }

  @override
  Future<FlipperRpcBatch<T>> callRpc<T extends GeneratedMessage>(
    Main request,
    T? Function(Main frame) pick, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
  }) async {
    final frames = _framesFor(request);
    final items = <T>[];
    for (final frame in frames) {
      onFrame?.call(frame);
      final picked = pick(frame);
      if (picked != null) items.add(picked);
    }
    return FlipperRpcBatch<T>(
      commandId: 0,
      request: request,
      frames: frames,
      items: items,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late io.Directory root;

  setUpAll(() {
    // The manifest cache is filed under the device's name off the documents
    // directory, which the test process cannot otherwise move.
    root = io.Directory.systemTemp.createTempSync('apps_failed_state');
    debugUseDocumentsRoot(root);
  });

  tearDownAll(() {
    debugUseDocumentsRoot(null);
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on io.FileSystemException {
      return;
    }
  });

  group('the list of installed apps', () {
    late _RefusingFlipper client;
    late ManifestRegistry manifests;

    setUp(() {
      client = _RefusingFlipper();
      manifests = ManifestRegistry(client: client);
    });

    test('knows it could not be read', () async {
      client.refuses = StateError('ERROR_STORAGE_NOT_READY');

      await manifests.refresh();

      expect(manifests.failed, isTrue);
    });

    // An empty answer is an answer: this Flipper has no apps installed, and
    // the screen is right to say so.
    test('does not confuse an empty answer with no answer', () async {
      await manifests.refresh();

      expect(manifests.failed, isFalse);
      expect(manifests.all, isEmpty);
    });

    test('starts out knowing nothing either way', () {
      expect(manifests.failed, isFalse);
    });

    // The link going away halfway leaves the listing and refuses the files.
    test('is not the whole list when an app in it was not read', () async {
      client
        ..packApps = ['mine']
        ..refusesFiles = StateError('ERROR_STORAGE_NOT_READY');
      await manifests.ensureFresh();
      expect(manifests.failed, isTrue);
      expect(manifests.loaded, isFalse);

      client.refusesFiles = null;
      await manifests.ensureFresh();
      expect(manifests.all, hasLength(1));
      expect(manifests.loaded, isTrue);
    });

    // One line for all of them: a line each would crowd real errors out.
    test('says once what was not read', () async {
      recordKeptLines();
      client
        ..packApps = ['mine', 'yours']
        ..refusesFiles = StateError('ERROR_STORAGE_NOT_READY');

      await manifests.refresh();

      expect(keptLines, [
        allOf(contains('2 of 2 not read'), contains('ERROR_STORAGE_NOT_READY')),
      ]);
    });

    // The folder comes with the first install.
    test('is an empty list on a Flipper that never had one', () async {
      client.refusesStorage = FlipperRpcStorageNotExistException(
        Main(commandStatus: CommandStatus.ERROR_STORAGE_NOT_EXIST),
      );

      await manifests.refresh();

      expect(manifests.failed, isFalse);
      expect(manifests.loaded, isTrue);
      expect(manifests.all, isEmpty);
    });

    test('is not the whole list while it is read again', () async {
      await manifests.refresh();
      expect(manifests.loaded, isTrue);

      final again = manifests.refresh(force: true);
      expect(manifests.loaded, isFalse);

      await again;
      expect(manifests.loaded, isTrue);
    });

    // A read that works after one that did not has to clear it, or the
    // screen keeps apologising for a failure that is over.
    test('forgets a failure once a read gets through', () async {
      client.refuses = StateError('ERROR_STORAGE_NOT_READY');
      await manifests.refresh();
      expect(manifests.failed, isTrue);

      client.refuses = null;
      await manifests.refresh(force: true);

      expect(manifests.failed, isFalse);
    });
  });

  group('the check for updates', () {
    late _RefusingFlipper client;
    late UpdateRegistry updates;

    setUp(() {
      client = _RefusingFlipper();
      final api = AppsCatalogApi();
      final catalog = CatalogContext(client: client, api: api);
      final manifests = ManifestRegistry(client: client);
      updates = UpdateRegistry(
        client: client,
        api: api,
        manifests: manifests,
        engine: InstallEngine(
          client: client,
          api: api,
          manifests: manifests,
          catalog: catalog,
          sources: AppSourceRegistry(
            catalog: CatalogBinarySource(api: api, catalog: catalog),
            atp: AtpBinarySource(AtpSource.instance),
          ),
          onInstalled: ({
            required String alias,
            required String devicePath,
            required List<int> fapBytes,
          }) async {},
        ),
        catalog: catalog,
      );
    });

    // The count is zero whether everything is current or nothing could be
    // checked, and the badge rendered only above zero - so a failure looked
    // exactly like being up to date.
    test('knows it never finished', () async {
      client.refuses = StateError('ERROR_STORAGE_NOT_READY');

      await updates.refresh();

      expect(updates.count, 0);
      expect(updates.failed, isTrue);
    });

    test('starts out knowing nothing either way', () {
      expect(updates.failed, isFalse);
    });

    // Or the badge keeps apologising for a check that has since succeeded.
    test('forgets it once a check gets through', () async {
      client.refuses = StateError('ERROR_STORAGE_NOT_READY');
      await updates.refresh();
      expect(updates.failed, isTrue);

      client.refuses = null;
      await updates.refresh(force: true);

      expect(updates.failed, isFalse);
    });

    // What a list of "the apps that need an update" asks before it is empty.
    test('is an answer only once it got through', () async {
      expect(updates.checked, isFalse);

      client.refuses = StateError('ERROR_STORAGE_NOT_READY');
      await updates.refresh();
      expect(updates.checked, isFalse);

      client.refuses = null;
      await updates.refresh();
      expect(updates.checked, isTrue);

      client.refuses = StateError('ERROR_STORAGE_NOT_READY');
      updates.catalog.resetDeviceState();
      await updates.refresh(force: true);
      expect(updates.checked, isFalse, reason: 'the last one did not');

      client.refuses = null;
      await updates.ensureFresh();
      expect(updates.checked, isTrue, reason: 'so it was made again');
    });

    test('is no answer while it is made again', () async {
      await updates.refresh();
      expect(updates.checked, isTrue);

      updates.catalog.resetDeviceState();
      final again = updates.refresh();
      expect(updates.manifests.loaded, isTrue);
      expect(updates.checked, isFalse);

      await again;
      expect(updates.checked, isTrue);
    });

    // The rest of it would be asked of one Flipper and noted for another.
    test('ends with the Flipper it began on', () async {
      await updates.catalog.ensureDeviceFilters();
      client.tokens.addAll([false, false]);

      await updates.refresh(force: true);

      expect(client.listings, 0);
      expect(updates.checked, isFalse);
    });

    // There it asks nobody, and says so in neither the count nor [failed].
    test('is no answer in manager-only mode, nor after it', () async {
      updates.catalog.mode.value = CatalogMode.managerOnly;
      await updates.refresh();
      expect(updates.failed, isFalse);
      expect(updates.checked, isFalse);

      updates.catalog.mode.value = CatalogMode.normal;
      expect(updates.checked, isFalse);

      await updates.ensureFresh();
      expect(updates.checked, isTrue);
    });

    // The list of what is installed keeps its failure to itself, so the check
    // went on over no apps at all.
    test('is no answer while the installed apps are not known', () async {
      client.refusesStorage = StateError('ERROR_STORAGE_NOT_READY');
      await updates.ensureFresh();
      expect(updates.failed, isFalse);
      expect(updates.checked, isFalse);

      client.refusesStorage = null;
      await updates.ensureFresh();
      expect(updates.checked, isTrue);

      client.refusesStorage = StateError('ERROR_STORAGE_NOT_READY');
      await updates.refresh(force: true);
      expect(updates.checked, isFalse, reason: 'the list came back short');

      client.refusesStorage = null;
      await updates.ensureFresh();
      expect(updates.checked, isTrue, reason: 'it was read again');
    });

    // All-the-plugins reads the same list again on its own.
    test('is no answer once that list came back short', () async {
      await updates.ensureFresh();
      expect(updates.checked, isTrue);

      client.refusesStorage = StateError('ERROR_STORAGE_NOT_READY');
      await updates.manifests.refresh(force: true);

      expect(updates.checked, isFalse);
    });

    test('is no answer for a pack whose index is not here', () async {
      addTearDown(() => AtpSource.debugFetchReleaseIndex = null);
      AtpSource.debugFetchReleaseIndex = () async => '';
      await AtpSource.instance.downloadLatest();
      await updates.ensureFresh();
      expect(updates.checked, isTrue, reason: 'no app is from the pack');

      client.packApps = ['mine'];
      await updates.refresh(force: true);
      expect(updates.count, 0);
      expect(updates.checked, isFalse);

      AtpSource.debugFetchReleaseIndex = () async => '''
[86.0 f7 v2]
base:https://example.invalid/base.tgz
mine:2.0:Tools:base:10:new::Mine
''';
      await AtpSource.instance.downloadLatest();
      await updates.ensureFresh();
      expect(updates.count, 1);
      expect(updates.checked, isTrue);
    });
  });

  group('the plugin pack', () {
    setUp(() {
      addTearDown(() => AtpSource.debugFetchReleaseIndex = null);
    });

    test('knows the release could not be fetched', () async {
      AtpSource.debugFetchReleaseIndex = () async =>
          throw StateError('no network');

      await AtpSource.instance.downloadLatest();

      expect(AtpSource.instance.failed, isTrue);
    });

    // The quiet half. The fetch decides there is nothing to take - a
    // rate-limit object in place of the release, or a release with no index
    // asset - and raises nothing, so the catch never runs.
    test('knows an empty answer is not a release with no apps', () async {
      AtpSource.debugFetchReleaseIndex = () async => null;

      await AtpSource.instance.downloadLatest();

      expect(AtpSource.instance.failed, isTrue);
    });

    test('forgets it once a release comes back', () async {
      AtpSource.debugFetchReleaseIndex = () async =>
          throw StateError('no network');
      await AtpSource.instance.downloadLatest();
      expect(AtpSource.instance.failed, isTrue);

      AtpSource.debugFetchReleaseIndex = () async => '{"blocks":[]}';
      await AtpSource.instance.downloadLatest();

      expect(AtpSource.instance.failed, isFalse);
    });
  });
}
