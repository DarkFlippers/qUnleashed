import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flipperlib/flipperlib.dart' hide File;
// Not exported by the package root, and `FlipperClient` declares `transport`,
// which the chunked write reads.
import 'package:flipperlib/src/transport/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/pages/apps/catalog/widgets/install_failure.dart';
import 'package:qunleashed/pages/apps/data/binary_sources.dart';
import 'package:qunleashed/pages/apps/data/catalog_api.dart';
import 'package:qunleashed/pages/apps/data/catalog_context.dart';
import 'package:qunleashed/pages/apps/data/install_engine.dart';
import 'package:qunleashed/pages/apps/data/manifest_registry.dart';
import 'package:qunleashed/pages/apps/data/models/card.dart';
import 'package:qunleashed/pages/apps/data/models/plan.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/paths.dart';

import 'kept_lines.dart';

/// What the user is told when the engine itself refuses an install.
///
/// These used to be English sentences written for the log - a path, a sha256
/// and the one it was expected to be - shown as the toast in every language.
/// The detail still goes to the log; the toast says what to do.

/// A Flipper that takes every write, and reports [reportedMd5] for whatever
/// was written when it is set.
class _Flipper implements FlipperClient {
  /// The checksum the Flipper reports after a write. Null reports the real
  /// one of the bytes sent.
  String? reportedMd5;

  final Map<String, List<int>> written = {};

  /// Whether RPC is up. A dropped write takes it down.
  bool ready = true;

  /// Drops the link at every write instead of taking it, when set.
  bool dropWrites = false;

  /// Writes started, dropped or not.
  int writes = 0;

  @override
  bool get isConnected => ready;
  @override
  bool get isRpcReady => ready;
  @override
  FlipperMode get mode => FlipperMode.rpc;
  @override
  DeviceToken get deviceToken => DeviceToken.fixed(current: true);
  @override
  Transport? get transport => null;
  @override
  bool isLinkDropError(Object e) => false;
  @override
  String? getName() => 'TestFlipper';
  @override
  Future<String> awaitName() async => 'TestFlipper';
  @override
  Future<Map<String, String>> awaitDeviceInfo() async => const {
    'hardware_target': '7',
    'firmware_api_major': '86',
    'firmware_api_minor': '0',
  };
  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) => body();

  List<Main> _framesFor(Main request) {
    if (request.hasStorageMd5sumRequest()) {
      final path = request.storageMd5sumRequest.path;
      final sum = reportedMd5 ?? '${md5.convert(written[path] ?? const [])}';
      return [Main(storageMd5sumResponse: Md5sumResponse(md5sum: sum))];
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
  }) async => _framesFor(request);

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    bool retainFrames = true,
    bool interleavable = false,
  }) async {
    writes++;
    if (dropWrites) {
      ready = false;
      throw StateError('link gone');
    }
    await send((frame) async {
      final write = frame.storageWriteRequest;
      (written[write.path] ??= []).addAll(write.file.data);
    });
    return const [];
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
    return FlipperRpcBatch<T>(
      commandId: 0,
      request: request,
      frames: frames,
      items: [for (final frame in frames) ?pick(frame)],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A catalog that hands out one animation plan and one body for every file.
class _Api extends AppsCatalogApi {
  InstallPlan plan = const InstallPlan(
    files: [],
    manifestPath: null,
    entry: null,
  );
  Uint8List body = Uint8List(0);

  @override
  Future<InstallPlan> fetchAnimationPlan(String versionId) async => plan;

  @override
  Future<Uint8List> fetchPlanFile(String uri) async => body;
}

AppCard card(String alias) => AppCard.fromJson({
  'id': '$alias-uid',
  'alias': alias,
  'category_id': 'Misc',
  'author': 'nobody',
  'current_version': {'id': 'v1', 'name': alias, 'version': '1.0'},
});

/// Any run of hex long enough to be a digest.
final RegExp _digest = RegExp(r'[0-9a-f]{32}');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(recordKeptLines);

  late _Flipper client;
  late _Api api;
  late InstallEngine engine;
  late io.Directory root;

  setUpAll(() {
    root = io.Directory.systemTemp.createTempSync('install_engine_failures');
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

  setUp(() {
    client = _Flipper();
    api = _Api();
    final catalog = CatalogContext(client: client, api: api);
    engine = InstallEngine(
      client: client,
      api: api,
      manifests: ManifestRegistry(client: client),
      catalog: catalog,
      source: CatalogBinarySource(api: api, catalog: catalog),
      onInstalled: ({
        required String alias,
        required String devicePath,
        required List<int> fapBytes,
      }) async {},
    );
  });

  /// What the user is shown for the failure the engine kept for [alias].
  String said(String alias) {
    final failure = engine.takeFailure(alias);
    expect(failure, isNotNull, reason: 'no failure kept for $alias');
    return installFailureText(l10n, failure!);
  }

  final frame = utf8.encode('a frame');
  final sha = sha256.convert(frame).toString();
  InstallPlan planOf(String sha256) => InstallPlan(
    files: [
      PlanFile(
        devicePath: '/ext/dolphin/wave/frame_0.bm',
        uri: 'https://catalog.test/frame_0.bm',
        size: frame.length,
        sha256: sha256,
      ),
    ],
    manifestPath: null,
    entry: const PlanManifestEntry(name: 'wave'),
  );

  test('a menu style the firmware would not list says so', () async {
    expect(await engine.installMenuStyle(card('not_a_style')), isFalse);

    expect(said('not_a_style'), l10n.appsErrorMenuStyleName);
    expect(keptLines.any((l) => l.contains('not_a_style.fal')), isTrue);
  });

  test('an animation plan with nothing in it says so', () async {
    expect(await engine.installAnimation(card('wave')), isFalse);

    expect(said('wave'), l10n.appsErrorEmptyPlan);
  });

  test('a download that does not match its sha256 asks for a retry, and the '
      'digests go to the log only', () async {
    final wrong = 'f' * 64;
    api
      ..plan = planOf(wrong)
      ..body = Uint8List.fromList(frame);

    expect(await engine.installAnimation(card('wave')), isFalse);

    final text = said('wave');
    expect(text, l10n.appsErrorDownloadDamaged);
    expect(text, isNot(contains(_digest)));
    expect(keptLines.any((l) => l.contains(wrong) && l.contains(sha)), isTrue);
  });

  test('an upload the Flipper checksums differently asks for a retry, and '
      'the digests go to the log only', () async {
    final reported = 'e' * 32;
    client.reportedMd5 = reported;
    api
      ..plan = planOf(sha)
      ..body = Uint8List.fromList(frame);

    expect(await engine.installAnimation(card('wave')), isFalse);

    final text = said('wave');
    expect(text, l10n.appsErrorUploadDamaged);
    expect(text, isNot(contains(_digest)));
    expect(keptLines.any((l) => l.contains(reported)), isTrue);
  });

  group('a link that keeps dropping', () {
    setUp(() {
      api
        ..plan = planOf(sha)
        ..body = Uint8List.fromList(frame);
      client.dropWrites = true;
    });

    /// Waits, in real time, until [ok] holds. A fixed number of event-queue
    /// turns is not a wait here: the first attempt saves the frames to the
    /// dolphin library on disk before it writes to the Flipper, and under a
    /// loaded suite that file I/O outlasts any count of them.
    Future<void> until(bool Function() ok, String what) async {
      final waited = Stopwatch()..start();
      while (!ok()) {
        if (waited.elapsed > const Duration(seconds: 10)) {
          fail('never saw $what');
        }
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    }

    /// Until the write in flight has dropped and the engine has put the task
    /// back in the queue to wait for the link.
    Future<void> dropped() async {
      await until(
        () =>
            !client.ready &&
            engine.actions['wave']?.stage == AppActionStage.queued,
        'the write drop and the task queued again',
      );
      // What is left of the requeue is the worker's own microtasks.
      await pumpEventQueue();
    }

    /// Brings the link back, the way a reconnect does, after each drop until
    /// [done] settles or [times] reconnects have happened.
    Future<void> reconnect(Future<bool> done, {int times = 20}) async {
      var settled = false;
      done.whenComplete(() => settled = true).ignore();
      for (var i = 0; i < times && !settled; i++) {
        await until(
          () =>
              settled ||
              (!client.ready &&
                  engine.actions['wave']?.stage == AppActionStage.queued),
          'the install settle or its write drop',
        );
        await pumpEventQueue();
        if (settled) break;
        client.ready = true;
        engine.handleConnect();
      }
      await until(() => settled, 'the install settle');
    }

    test('ends the install with a failure that says so', () async {
      final done = engine.installAnimation(card('wave'));
      await reconnect(done);

      expect(await done, isFalse);
      expect(client.writes, greaterThan(1), reason: 'it was retried');
      expect(said('wave'), l10n.appsErrorLinkKeptDropping);
      expect(engine.actions, isEmpty);
    });

    test('says nothing when the user cancelled it meanwhile', () async {
      final done = engine.installAnimation(card('wave'));
      await dropped();
      expect(client.writes, 1);

      // Waiting for the link, so the cancel takes it out of the queue.
      engine.cancel('wave');
      await reconnect(done);

      expect(await done, isFalse);
      expect(engine.takeFailure('wave'), isNull);
      expect(engine.actions, isEmpty);
    });
  });
}
