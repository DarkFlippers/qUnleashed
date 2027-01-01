import 'dart:async';
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/filelist/empty_view.dart';
import 'package:qunleashed/components/filelist/toolbar.dart';
import 'package:qunleashed/pages/apps/catalog/controller.dart' hide CatalogMode;
import 'package:qunleashed/pages/apps/catalog/detail_page.dart';
import 'package:qunleashed/pages/apps/data/apps_backend.dart';
import 'package:qunleashed/pages/apps/data/atp/atp_source.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/catalog_mode.dart';
import 'package:qunleashed/pages/apps/data/models/card.dart';
import 'package:qunleashed/pages/apps/data/models/detail.dart';
import 'package:qunleashed/pages/apps/data/version_step.dart';
import 'package:qunleashed/pages/apps/manager/install_page.dart';
import 'package:qunleashed/pages/apps/manager/page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/paths.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'fap_fixture.dart';
import 'firmware_fixture.dart';
import 'install_engine_fakes.dart';
import 'pump_fresh.dart';
import 'pump_until.dart';

/// Narrowing the two apps-manager lists to the apps that need an update, or
/// that were built for another firmware. #785, and #7 before it.
///
/// All-the-plugins has a newer build of one app on the Flipper, the same of
/// another and an older one of the third. Two are built for an older firmware:
/// one copied there by hand, one whose file was never copied here. The last is
/// no app at all.
class _Flipper with FlipperRpcFake, ArchiveRpcFake {
  static const _apps = {
    'stale': (build: 'old', api: '86.0'),
    'current': (build: 'md5b', api: '86.0'),
    'ahead': (build: 'md5x', api: '86.0'),
    'remote': (build: 'md5r', api: '81.0'),
    'catalog': (build: 'v1', api: '81.0'),
  };

  bool connected = true;

  /// Whether an app from the catalog is installed too. It has no copy here
  /// unless a test writes one.
  bool withCatalogApp = false;

  /// Holds the check for updates, which asks for this first.
  Completer<void>? holdsInfo;

  /// Holds a read of what is installed, which looks for its cache first.
  Completer<void>? holdsName;

  @override
  Future<String> awaitName() async {
    await holdsName?.future;
    return archiveTestDevice;
  }

  Map<String, String> info = const {
    'hardware_target': '7',
    'firmware_api_major': '86',
    'firmware_api_minor': '0',
  };

  @override
  bool get isConnected => connected;

  @override
  String? get scopedDeviceId => connected ? archiveTestDevice : null;

  /// As the client does it: the link is there, and then it is told.
  void arrive() {
    connected = true;
    announceLink();
  }

  @override
  DeviceToken get deviceToken => DeviceToken.fixed(current: true);

  @override
  Future<Map<String, String>> awaitDeviceInfo() async {
    await holdsInfo?.future;
    return info;
  }

  bool refusesStorage = false;

  @override
  List<Main> framesFor(Main request) {
    if (refusesStorage) throw StateError('ERROR_STORAGE_NOT_READY');
    if (request.hasStorageListRequest()) {
      return [
        listingOf({
          kManifestsRoot: [
            for (final app in _apps.keys)
              if (app != 'catalog' || withCatalogApp) tag('$app.fim'),
          ],
        }, request.storageListRequest.path),
      ];
    }
    if (request.hasStorageReadRequest()) {
      final name = request.storageReadRequest.path.split('/').last;
      final app = name.substring(0, name.length - 4);
      final (:build, :api) = _apps[app]!;
      return [
        packManifest(
          app,
          uid: app == 'catalog' ? app : null,
          build: build,
          api: api,
        ),
      ];
    }
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The catalog with one app in it, offered as version 5.0 in [build].
class _Catalog extends AppsCatalogController {
  _Catalog(AppsBackend backend, {required String build})
    : api = _OneApp(build),
      super(backend: backend);

  @override
  final AppsCatalogApi api;

  int reads = 0;

  @override
  Future<void> readInstalledVersion(AppCard app) {
    reads++;
    return super.readInstalledVersion(app);
  }

  /// As an install does with each step of its progress.
  void step() => notifyListeners();
}

class _OneApp extends AppsCatalogApi {
  _OneApp(this.build);

  final String build;

  @override
  Future<AppDetail> fetchApp(
    String idOrAlias, {
    bool? isLatestReleaseVersion,
  }) async => AppDetail.fromJson({
    'id': 'catalog',
    'alias': 'catalog',
    'current_version': {'id': build, 'name': 'Catalog', 'version': '5.0'},
  });
}

const _index = '''
[86.0 f7 v2]
base:https://example.invalid/base.tgz
stale:9.0:Tools:base:10:md5a::The stale app
current:4.2:Tools:base:10:md5b::The current app
ahead:0.1:GPIO:base:10:md5c::The ahead app
absent:1.0:GPIO:base:10:md5d::The absent app
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useTempArchiveRoot('apps_status_filter');

  late _Flipper client;
  late AppsBackend backend;

  setUp(() async {
    SharedPreferences.setMockInitialValues(const {});
    AtpSource.debugFetchReleaseIndex = () async => _index;
    addTearDown(() => AtpSource.debugFetchReleaseIndex = null);
    final apps = await appsBackupDirectory(archiveTestDevice);
    for (final (name, api) in [
      ('Tools/stale', 86),
      ('Tools/current', 86),
      ('Tools/ahead', 86),
      ('Misc/byhand', 80),
    ]) {
      final file = io.File('${apps.path}/$name.fap');
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(buildFap(apiMajor: api));
    }
    io.File('${apps.path}/Misc/broken.fap').writeAsStringSync('no app');
    // What an earlier test read off its Flipper is kept there.
    final known = await installedCatalogFile(archiveTestDevice);
    if (known.existsSync()) known.deleteSync();
    client = _Flipper();
    backend = AppsBackend(client: client);
    backend.mode.value = CatalogMode.normal;
    addTearDown(client.close);
    await backend.ensureIndex();
  });

  var width = 900.0;
  setUp(() => width = 900);

  Future<void> mount(WidgetTester tester, Widget page) => pumpFresh(
    tester,
    home: page,
    window: Size(width, 1600),
    // Every letter of the test font is as wide as it is high, and the
    // page's title does not fit a phone in it.
    textScale: width < 400 ? 0.5 : 1,
  );

  /// Waits for the last thing opening a page reads. A test that ended before it
  /// would leave a file open, and Windows does not delete the folder then.
  Future<void> filesRead(WidgetTester tester) async {
    await runUntil(
      tester,
      () => backend.device.apps.where((app) => app.fapChecked).length == 5,
      reason: 'every app file is read',
    );
    await runTurns(tester);
  }

  Future<void> appears(WidgetTester tester, Finder what, String reason) =>
      runUntil(tester, () => what.evaluate().isNotEmpty, reason: reason);

  Finder row(String app) => find.text('The $app app');

  /// Named by the file itself, since nothing installed it.
  final byHand = find.text('Test App');

  Future<void> pick(WidgetTester tester, String label) async {
    await tester.tap(find.byIcon(Icons.tune_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, label));
    await tester.pumpAndSettle();
  }

  /// Waits for [text] in place of the list. The choice starts a check of its
  /// own, so [text] can make way for "Checking…" once and has to come back.
  Future<void> says(WidgetTester tester, String text) async {
    Future<void> shown() =>
        appears(tester, find.text(text), 'the page says "$text"');
    await shown();
    await runTurns(tester, turns: 30);
    await shown();
  }

  group('the apps manager', () {
    Future<void> open(WidgetTester tester) async {
      await mount(tester, AppsManagerPage(backend: backend));
      await runUntil(
        tester,
        () => backend.updates.checked,
        reason: 'the check for updates finished',
      );
      await filesRead(tester);
      await tester.pumpAndSettle();
    }

    testWidgets('shows only the apps that need an update', (tester) async {
      await open(tester);
      expect(row('current'), findsOneWidget);
      expect(byHand, findsOneWidget);

      await pick(tester, l10n.appsFilterNeedsUpdate);

      expect(row('stale'), findsOneWidget);
      // The manager compares builds and not versions, on its badge too.
      expect(row('ahead'), findsOneWidget);
      expect(row('current'), findsNothing);
      expect(byHand, findsNothing);

      await pick(tester, l10n.filterAll);
      expect(row('current'), findsOneWidget);
    });

    // The copies here are all version 4.2. #890.
    testWidgets('shows what an update goes from and to', (tester) async {
      await open(tester);

      expect(find.text('4.2 → 9.0'), findsOneWidget);
      expect(find.text('4.2'), findsNWidgets(2), reason: 'nothing to update');
    });

    testWidgets('shows it under the name without a version column', (
      tester,
    ) async {
      width = 360;
      await open(tester);

      expect(find.text('4.2 → 9.0 · Tools'), findsOneWidget);
      expect(find.textContaining('4.2'), findsNWidgets(2));
    });

    testWidgets('shows only the apps for another firmware', (tester) async {
      await open(tester);
      expect(find.text('broken'), findsOneWidget);

      await pick(tester, l10n.appsFilterNotForFirmware);

      expect(row('stale'), findsNothing);
      expect(row('current'), findsNothing);
      expect(byHand, findsOneWidget);
      expect(row('remote'), findsOneWidget);
      expect(find.text('81.0'), findsOneWidget, reason: 'the row says why');
      expect(
        find.text('broken'),
        findsNothing,
        reason: 'a build for this firmware is not what it lacks',
      );
    });

    // Its manifest names the API of the catalog's own build. All-the-plugins
    // has nothing but its own builds.
    testWidgets('leaves out an app that was built from source', (tester) async {
      client.withCatalogApp = true;
      await mount(tester, AppsManagerPage(backend: backend));
      await filesRead(tester);
      await pick(tester, l10n.appsFilterNotForFirmware);
      await appears(tester, row('catalog'), 'it is judged by its manifest');

      backend.mode.value = CatalogMode.sourceBuild;
      await pick(tester, l10n.appsFilterNotForFirmware);
      await pick(tester, l10n.appsFilterNotForFirmware);

      expect(row('catalog'), findsNothing);
      expect(row('remote'), findsOneWidget);
      expect(byHand, findsOneWidget);
      await runTurns(tester);
    });

    // An empty list there would read as "everything is up to date".
    testWidgets('says when the updates were not checked', (tester) async {
      backend.mode.value = CatalogMode.managerOnly;
      await mount(tester, AppsManagerPage(backend: backend));
      await filesRead(tester);
      await tester.pumpAndSettle();

      await pick(tester, l10n.appsFilterNeedsUpdate);
      await says(tester, l10n.appsUpdatesNotChecked);
      expect(find.text(l10n.appsNothingMatches), findsNothing);

      backend.mode.value = CatalogMode.normal;
      await appears(tester, row('stale'), 'there is a catalog to ask now');
      await runTurns(tester);
    });

    testWidgets('looks the apps up once a Flipper connects', (tester) async {
      client.connected = false;
      await mount(tester, AppsManagerPage(backend: backend));
      await filesRead(tester);
      await pick(tester, l10n.appsFilterNotForFirmware);
      await says(tester, l10n.managerConnectDevice);

      client.arrive();
      await appears(tester, row('remote'), 'the choice was still there');
      await runTurns(tester);
    });

    // The firmware and the catalog to ask are only known then.
    testWidgets('waits with the check until the mode has settled', (
      tester,
    ) async {
      client.connected = false;
      await mount(tester, AppsManagerPage(backend: backend));
      await filesRead(tester);

      client.connected = true;
      backend.mode.value = CatalogMode.resolving;
      await pick(tester, l10n.appsFilterNeedsUpdate);
      await says(tester, l10n.appsChecking);
      expect(backend.manifests.loaded, isFalse);

      backend.mode.value = CatalogMode.normal;
      await appears(tester, row('stale'), 'the check began');
      await runTurns(tester);
    });

    testWidgets('checks the updates when they are asked for', (tester) async {
      client.connected = false;
      await mount(tester, AppsManagerPage(backend: backend));
      await filesRead(tester);
      expect(backend.updates.checked, isFalse);

      await pick(tester, l10n.appsFilterNeedsUpdate);
      await says(tester, l10n.managerConnectDevice);
      await pick(tester, l10n.filterAll);

      client.connected = true;
      await pick(tester, l10n.appsFilterNeedsUpdate);
      await appears(tester, row('stale'), 'the check began with the choice');
      await runTurns(tester);
    });

    testWidgets('says when the firmware is not known', (tester) async {
      client.info = const {};
      await mount(tester, AppsManagerPage(backend: backend));
      await runUntil(
        tester,
        () => backend.updates.failed,
        reason: 'the Flipper did not say what it runs',
      );
      await filesRead(tester);

      await pick(tester, l10n.appsFilterNotForFirmware);
      await says(tester, l10n.fapCompatUnknown);
    });

    testWidgets('says when the installed apps could not be read', (
      tester,
    ) async {
      client.refusesStorage = true;
      await mount(tester, AppsManagerPage(backend: backend));
      await filesRead(tester);
      await tester.pumpAndSettle();
      await pick(tester, l10n.appsFilterNotForFirmware);
      // The copy of `byhand` is known without the Flipper; it is in Misc.
      await pick(tester, 'Tools');
      await says(tester, l10n.appsLoadFailed);
      expect(find.text(l10n.appsNothingMatches), findsNothing);

      client.refusesStorage = false;
      await tester.drag(find.byType(ArchiveEmptyView), const Offset(0, 400));
      await runUntil(
        tester,
        () => row('remote').evaluate().isNotEmpty,
        reason: 'pulling the list down read them',
        frame: const Duration(milliseconds: 50),
      );
      await runTurns(tester);
      await tester.pumpAndSettle();
    });

    testWidgets('says when the updates are being checked', (tester) async {
      client.holdsInfo = Completer();
      await mount(tester, AppsManagerPage(backend: backend));
      await filesRead(tester);
      await runUntil(
        tester,
        () => backend.updates.loading,
        reason: 'the check for updates began',
      );

      await pick(tester, l10n.appsFilterNeedsUpdate);
      await says(tester, l10n.appsChecking);

      client.holdsInfo!.complete();
      await appears(tester, row('stale'), 'and then it came up by itself');
      await runTurns(tester);
    });

    // The copies kept here are read first, and the check has not begun yet.
    testWidgets('says so from the first moment on', (tester) async {
      client.connected = false;
      await mount(tester, AppsManagerPage(backend: backend));
      await filesRead(tester);

      client.connected = true;
      await pick(tester, l10n.appsFilterNotForFirmware);
      await pick(tester, 'Tools');
      expect(find.text(l10n.appsChecking), findsOneWidget);
      await runTurns(tester);
    });
  });

  test('a version step has an arrow only between two versions', () {
    expect(versionStep('1.1', '1.2'), '1.1 → 1.2');
    expect(versionStep('1.1', '1.1'), '1.1');
    expect(versionStep('1.1', null), '1.1');
    expect(versionStep('1.1', ''), '1.1');
    expect(versionStep(null, '1.2'), '1.2');
    expect(versionStep(null, null), '—');
  });

  group("an app's page in the catalog", () {
    Finder version(String text) => find.textContaining(
      '${l10n.appMetaVersion}: $text',
      findRichText: true,
    );

    /// Runs [body] with the page open, and closes the page after it.
    Future<void> withPage(
      WidgetTester tester, {
      required String build,
      required Future<void> Function(_Catalog catalog) body,
      bool withCopy = true,
    }) async {
      client.withCatalogApp = true;
      if (withCopy) {
        // Real files, which the test's clock does not wait for.
        final apps = await tester.runAsync(
          () => appsBackupDirectory(archiveTestDevice),
        );
        final copy = io.File('${apps!.path}/Tools/catalog.fap')
          ..writeAsBytesSync(buildFap());
        addTearDown(copy.deleteSync);
      }
      unawaited(backend.manifests.ensureFresh());
      await runUntil(
        tester,
        () => backend.manifests.loaded,
        reason: 'what is installed is known',
      );
      final controller = _Catalog(backend, build: build);
      addTearDown(controller.dispose);
      final (device, _) = mountedDevice();
      await tester.pumpWidget(
        wrapWithDevice(
          AppDetailPage(alias: 'catalog', controller: controller),
          device,
        ),
      );
      await appears(tester, version(''), 'the page is there');
      await runTurns(tester);
      await body(controller);
      await closeDevice(tester, device);
    }

    testWidgets('reads the installed version when there is an update', (
      tester,
    ) async {
      await withPage(
        tester,
        build: 'v2',
        body: (_) => appears(tester, version('4.2 → 5.0'), 'the file was read'),
      );
    });

    testWidgets('names one version without an update', (tester) async {
      await withPage(
        tester,
        build: 'v1',
        body: (catalog) async {
          expect(version('5.0'), findsOneWidget);
          expect(catalog.reads, 0);
        },
      );
    });

    testWidgets('looks for a copy that is not there only once', (tester) async {
      await withPage(
        tester,
        build: 'v2',
        withCopy: false,
        body: (catalog) async {
          for (var i = 0; i < 3; i++) {
            catalog.step();
            await runTurns(tester, turns: 3);
          }
          expect(catalog.reads, 1);
          expect(version('5.0'), findsOneWidget);
        },
      );
    });
  });

  group('All-the-plugins', () {
    Future<void> open(WidgetTester tester) async {
      await mount(tester, AtpInstallPage(backend: backend));
      await appears(tester, row('absent'), 'the pack is listed');
      await filesRead(tester);
      await tester.pumpAndSettle();
    }

    testWidgets('shows what installing goes from and to', (tester) async {
      await open(tester);

      expect(find.text('4.2 → 9.0'), findsOneWidget);
      expect(find.text('4.2 → 0.1'), findsOneWidget);
      expect(find.text('4.2'), findsOneWidget, reason: 'the same version');
      expect(find.text('1.0'), findsOneWidget, reason: 'not installed');
    });

    testWidgets('shows it under the name without a version column', (
      tester,
    ) async {
      width = 360;
      await open(tester);

      expect(
        find.text('4.2 → 9.0 · ${l10n.appIdInstalled('stale')}'),
        findsOneWidget,
      );
      expect(find.text(l10n.appIdInstalled('current')), findsOneWidget);
      expect(find.text('absent'), findsOneWidget);
    });

    // The pack's older build is marked in red, and is not an update.
    testWidgets('shows only the apps that need an update', (tester) async {
      await open(tester);
      expect(row('ahead'), findsOneWidget);

      await pick(tester, l10n.appsFilterNeedsUpdate);

      expect(row('stale'), findsOneWidget);
      expect(row('current'), findsNothing);
      expect(row('ahead'), findsNothing);
      expect(row('absent'), findsNothing);
    });

    testWidgets('narrows by folder and by update at once', (tester) async {
      await open(tester);

      await pick(tester, l10n.appsFilterNeedsUpdate);
      await pick(tester, 'GPIO');

      expect(row('stale'), findsNothing);
      expect(find.text(l10n.appsNothingMatches), findsOneWidget);
    });

    testWidgets('does not offer what only the manager can tell', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.byIcon(Icons.tune_rounded));
      await tester.pumpAndSettle();

      expect(find.text(l10n.appsFilterNeedsUpdate), findsOneWidget);
      expect(find.text(l10n.appsFilterNotForFirmware), findsNothing);
    });

    testWidgets('asks for a Flipper when there is none to compare with', (
      tester,
    ) async {
      client.connected = false;
      await open(tester);

      await pick(tester, l10n.appsFilterNeedsUpdate);
      await says(tester, l10n.managerConnectDevice);
      await pick(tester, l10n.filterAll);

      client.connected = true;
      await pick(tester, l10n.appsFilterNeedsUpdate);
      await appears(tester, row('stale'), 'they were read with the choice');
      await runTurns(tester);
    });

    testWidgets('looks the apps up once a Flipper connects', (tester) async {
      client.connected = false;
      await open(tester);
      await pick(tester, l10n.appsFilterNeedsUpdate);
      await says(tester, l10n.managerConnectDevice);

      client.arrive();
      await appears(tester, row('stale'), 'the choice was still there');
      await runTurns(tester);
    });

    testWidgets('waits with the check until the mode has settled', (
      tester,
    ) async {
      client.connected = false;
      await open(tester);

      client.connected = true;
      backend.mode.value = CatalogMode.resolving;
      await pick(tester, l10n.appsFilterNeedsUpdate);
      await says(tester, l10n.appsChecking);
      expect(backend.manifests.loaded, isFalse);

      backend.mode.value = CatalogMode.normal;
      await appears(tester, row('stale'), 'the check began');
      await runTurns(tester);
    });

    testWidgets('says so from the first moment on', (tester) async {
      client.connected = false;
      await open(tester);

      client.connected = true;
      await pick(tester, l10n.appsFilterNeedsUpdate);
      expect(find.text(l10n.appsChecking), findsOneWidget);
      await runTurns(tester);
    });

    testWidgets('says when the installed apps are being read', (tester) async {
      await open(tester);
      await pick(tester, l10n.appsFilterNeedsUpdate);

      client.holdsName = Completer();
      backend.manifests.handleDeviceChange();
      unawaited(backend.manifests.refresh());
      await says(tester, l10n.appsChecking);

      client.holdsName!.complete();
      await appears(tester, row('stale'), 'and then it came up by itself');
      await runTurns(tester);
    });

    testWidgets('says when the installed apps could not be read', (
      tester,
    ) async {
      client.refusesStorage = true;
      await open(tester);

      await pick(tester, l10n.appsFilterNeedsUpdate);
      await says(tester, l10n.appsUpdatesNotChecked);
    });
  });

  group('the filter sheet', () {
    late List<String?> folders;
    late List<String?> statuses;

    Future<void> pump(
      WidgetTester tester, {
      String? folder,
      String? status,
      bool withStatus = true,
    }) async {
      folders = [];
      statuses = [];
      final searchCtrl = TextEditingController();
      addTearDown(searchCtrl.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CategoryToolbar(
              searchCtrl: searchCtrl,
              query: '',
              filterVal: folder,
              filterOpts: const ['GPIO', 'Tools'],
              status: withStatus
                  ? (
                      selected: status,
                      opts: const [
                        (key: 'a', label: 'State A', icon: Icons.update),
                        (key: 'b', label: 'State B', icon: Icons.block),
                      ],
                      onChanged: statuses.add,
                    )
                  : null,
              catColor: const Color(0xFFCC241D),
              colors: fitTheme.extension<QAppColors>()!,
              onQueryChanged: (_) {},
              onFilterChanged: folders.add,
            ),
          ),
        ),
      );
    }

    testWidgets('leaves the folder alone when a status is picked', (
      tester,
    ) async {
      await pump(tester, folder: 'GPIO', status: 'a');
      expect(find.text('GPIO'), findsOneWidget, reason: 'on the button');
      expect(find.byIcon(Icons.update), findsOneWidget, reason: 'beside it');

      await pick(tester, 'State B');

      expect(statuses, ['b']);
      expect(folders, isEmpty);
    });

    testWidgets('drops the one in force when it is picked again', (
      tester,
    ) async {
      await pump(tester, folder: 'GPIO', status: 'a');

      await pick(tester, 'State A');
      await pick(tester, 'GPIO');

      expect(statuses, [null]);
      expect(folders, [null]);
    });

    testWidgets('drops both under All', (tester) async {
      await pump(tester, folder: 'GPIO', status: 'a');
      await pick(tester, l10n.filterAll);

      expect(statuses, [null]);
      expect(folders, [null]);
    });

    testWidgets('marks what is in force', (tester) async {
      for (final (folder, status, marked) in [
        (null, null, [l10n.filterAll]),
        (null, 'a', ['State A']),
        ('GPIO', null, ['GPIO']),
        ('GPIO', 'a', ['State A', 'GPIO']),
      ]) {
        await pump(tester, folder: folder, status: status);
        await tester.tap(find.byIcon(Icons.tune_rounded));
        await tester.pumpAndSettle();

        final rows = tester.widgetList<ListTile>(find.byType(ListTile));
        expect([
          for (final row in rows)
            if (row.trailing != null) (row.title! as Text).data,
        ], marked);

        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
      }
    });

    // The archive's sheets have no status, and there a second pick of the
    // same folder has always kept it.
    testWidgets('keeps the folder where there is no status', (tester) async {
      await pump(tester, folder: 'GPIO', withStatus: false);

      await pick(tester, 'GPIO');

      expect(folders, ['GPIO']);
    });
  });
}
