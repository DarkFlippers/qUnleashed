import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5;
import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/components/progress_button.dart';
import 'package:qunleashed/pages/apps/data/atp/atp_source.dart';
import 'package:qunleashed/pages/apps/data/binary_sources.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/catalog_context.dart';
import 'package:qunleashed/pages/apps/data/install_engine.dart';
import 'package:qunleashed/pages/apps/data/manifest_registry.dart';
import 'package:qunleashed/pages/apps/install_file/page.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/storage/paths.dart';

import 'card_flipper.dart';
import 'fap_fixture.dart';
import 'firmware_fixture.dart';
import 'kept_lines.dart';

/// A card that keeps the bytes of an app, and a link that comes and goes.
class _AppFlipper extends CardFlipper {
  _AppFlipper(super.files);

  bool ready = true;
  final _links = StreamController<FlipperConnectionState>.broadcast();

  void link({required bool up}) {
    ready = up;
    _links.add(FlipperConnectionState(mode: mode, device: null, connected: up));
  }

  @override
  bool get isRpcReady => ready;

  @override
  FlipperDevice? get connectedDevice => null;

  @override
  String? getName() => null;

  @override
  Stream<FlipperConnectionState> get connectionStream => _links.stream;

  @override
  DeviceToken get deviceToken => const DeviceToken.fixed(current: true);

  @override
  Future<String> awaitName() async => 'TestFlipper';

  @override
  Future<Map<String, String>> awaitDeviceInfo() async => const {
    'hardware_target': '7',
    'firmware_api_major': '86',
    'firmware_api_minor': '0',
  };

  /// [CardFlipper] keeps text. An app is not, so its bytes are kept as one
  /// character each.
  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    bool retainFrames = true,
    bool interleavable = false,
  }) async {
    if (writeFailure != null) throw writeFailure!;
    String? path;
    final body = StringBuffer();
    await send((frame) async {
      path = frame.storageWriteRequest.path;
      body.write(latin1.decode(frame.storageWriteRequest.file.data));
    });
    files[path!] = '$body';
    writes++;
    return const [];
  }

  @override
  List<Main> framesFor(Main request) {
    if (request.hasStorageMd5sumRequest()) {
      final body = files[request.storageMd5sumRequest.path]!;
      return [
        Main(
          storageMd5sumResponse: Md5sumResponse(
            md5sum: md5.convert(latin1.encode(body)).toString(),
          ),
        ),
      ];
    }
    return super.framesFor(request);
  }
}

/// A `.fap` from another app: what is on the page, which folder it goes to,
/// and what is asked before it replaces something.
void main() {
  late DeviceController device;
  late _AppFlipper flipper;
  late InstallEngine engine;
  late CatalogContext catalog;
  late List<String> told;
  late io.Directory root;
  final fap = buildFap();

  // An install caches the app's icon under the user's documents.
  setUpAll(() {
    root = io.Directory.systemTemp.createTempSync('install_file');
    debugUseDocumentsRoot(root);
  });
  tearDownAll(() {
    debugUseDocumentsRoot(null);
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  setUp(() {
    recordKeptLines();
    told = [];
    flipper = _AppFlipper({
      '/ext/apps/Tools/clock.fap': 'x',
      '/ext/apps/Games/doom.fap': 'x',
      '/ext/apps/Scripts/a.js': 'x',
      '/ext/apps/assets/b.bin': 'x',
    });
    final api = AppsCatalogApi();
    catalog = CatalogContext(client: flipper, api: api);
    engine = InstallEngine(
      client: flipper,
      api: api,
      manifests: ManifestRegistry(client: flipper),
      catalog: catalog,
      sources: AppSourceRegistry(
        catalog: CatalogBinarySource(api: api, catalog: catalog),
        atp: AtpBinarySource(AtpSource.instance),
      ),
      onInstalled: ({
        required String alias,
        required String devicePath,
        required List<int> fapBytes,
      }) async => told.add(devicePath),
    );
  });

  Future<void> settle(WidgetTester tester, {bool Function()? until}) async {
    for (var i = 0; i < (until == null ? 15 : 400); i++) {
      if (until?.call() ?? false) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> show(
    WidgetTester tester, {
    String name = 'snake.fap',
    Uint8List? bytes,
  }) async {
    (device, _) = mountedDevice();
    await tester.pumpWidget(
      wrapWithDevice(
        InstallFilePage(
          engine: engine,
          catalog: catalog,
          fileName: name,
          bytes: bytes ?? fap,
        ),
        device,
      ),
    );
    await settle(tester);
  }

  final install = find.widgetWithText(
    ProgressButton,
    l10nGlobal.appActionInstall,
  );

  Future<void> tapInstall(WidgetTester tester) async {
    await tester.tap(install);
    await settle(tester);
  }

  testWidgets('installs into Tools, byte for byte, and tells the app list', (
    tester,
  ) async {
    await show(tester);
    expect(find.text('Test App'), findsWidgets);
    await tapInstall(tester);
    await settle(tester, until: () => told.isNotEmpty);

    const path = '/ext/apps/Tools/snake.fap';
    expect(latin1.encode(flipper.files[path]!), fap);
    expect(told, [path]);
    expect(find.text(l10nGlobal.installFileDone('Tools')), findsOneWidget);
    expect(
      find.widgetWithText(ProgressButton, l10nGlobal.appActionOpen),
      findsOneWidget,
    );
    await closeDevice(tester, device);
  });

  testWidgets('offers the folders for apps, and takes the one chosen', (
    tester,
  ) async {
    await show(tester);
    await tester.tap(find.byIcon(Icons.arrow_drop_down));
    await settle(tester);
    expect(find.text('Games'), findsOneWidget);
    expect(find.text('Scripts'), findsNothing);
    expect(find.text('assets'), findsNothing);

    await tester.tap(find.text('Games'));
    await settle(tester);
    await tapInstall(tester);
    await settle(tester, until: () => told.isNotEmpty);
    expect(told, ['/ext/apps/Games/snake.fap']);
    await closeDevice(tester, device);
  });

  testWidgets('an app that is there is found, and replaced only on a yes', (
    tester,
  ) async {
    // Saved a second time by a browser: the same app all the same.
    await show(tester, name: 'doom (1).fap');
    expect(find.text('Games'), findsOneWidget);

    await tapInstall(tester);
    expect(find.text(l10nGlobal.installFileReplace('Games')), findsOneWidget);
    await tester.tap(find.text(l10nGlobal.commonCancel));
    await settle(tester);
    expect(flipper.files['/ext/apps/Games/doom.fap'], 'x');

    await tapInstall(tester);
    await tester.tap(find.text(l10nGlobal.fmConflictReplace));
    await settle(tester, until: () => told.isNotEmpty);
    expect(told, ['/ext/apps/Games/doom.fap']);
    expect(
      flipper.files.keys.where((f) => basename(f).startsWith('doom')),
      hasLength(1),
    );
    await closeDevice(tester, device);
  });

  testWidgets('with no Flipper it asks for one, and goes on when it is there', (
    tester,
  ) async {
    flipper.ready = false;
    await show(tester);
    expect(find.text(l10nGlobal.catalogConnectToInstall), findsOneWidget);
    expect(install, findsNothing);

    flipper.link(up: true);
    await settle(tester);
    expect(install, findsOneWidget);
    expect(find.text('Tools'), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('a Flipper that does not list its apps is asked again', (
    tester,
  ) async {
    flipper.silent.add('/ext/apps');
    await show(tester);
    expect(find.text(l10nGlobal.installFileFoldersFailed), findsOneWidget);
    expect(install, findsNothing);
    expect(keptLevels, [KeptLevel.caught]);

    flipper.silent.clear();
    await tester.tap(
      find.widgetWithText(ProgressButton, l10nGlobal.commonRetry.toUpperCase()),
    );
    await settle(tester);
    expect(install, findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('a card with no apps on it gets the folder made', (tester) async {
    flipper.files
      ..clear()
      ..['/ext/readme.txt'] = '';
    await show(tester);
    await tapInstall(tester);
    await settle(tester, until: () => told.isNotEmpty);
    expect(told, ['/ext/apps/Tools/snake.fap']);
    expect(flipper.folders, contains('/ext/apps/Tools'));
    await closeDevice(tester, device);
  });

  testWidgets('a failed install says so and can be tried again', (
    tester,
  ) async {
    flipper.writeFailure = StateError('ERROR_STORAGE_NOT_READY');
    await show(tester);
    await tapInstall(tester);

    expect(find.text(l10nGlobal.installFileFailed), findsOneWidget);
    expect(told, isEmpty);
    expect(install, findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('what is no app has no Install', (tester) async {
    await show(tester, bytes: Uint8List.fromList([1, 2, 3]));
    expect(find.byType(ProgressButton), findsNothing);
    await closeDevice(tester, device);
  });
}
