// A Flipper and an engine for the seed-recovery tests.
//
// Shared rather than copied, because two suites need the same device: the
// controller tests drive it directly, and the page test drives it through the
// widget tree. `test/fake_app_client.dart` records why that is the moment to
// pull one out.
//
// The client is faked at `callRpcFrames`, `callRpcFramesMulti` and `callRpc`.
// The first two are what the storage calls are built on. `callRpc` is a method
// on the client rather than one of the extensions over it, so a fake that
// stops at the frame level never gets asked and `storageStat` dies in
// `noSuchMethod` before reaching any of this.
import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
// Not exported by the package root, and storageWriteChunked reads it off the
// client to size its frames - so a fake has to answer it by name. The archive
// tests reach for it the same way, for the same call.
import 'package:flipperlib/src/transport/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/pages/tools/subghz/seed/faaccrack_recoverer.dart';
import 'package:qunleashed/pages/tools/subghz/seed/seed_controller.dart';
import 'package:qunleashed/pages/tools/subghz/seed/seed_models.dart';
import 'package:qunleashed/pages/tools/subghz/seed/seed_page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

/// A capture the parser accepts, as the Flipper-side app writes one.
const seedCaptureFixture = '''
Filetype: Flipper SubGhz Seed Capture
Version: 1
Manufacturer: Genius
Frequency: 433920000
Fix: A0DC9330
Hops: 3
Hop: 29389EF7
Hop: 40101499
Hop: A1F9C88F
''';

/// The same capture with its frequency line taken out: solvable, not writable.
///
/// The frequency is not recoverable from the fix and the hops, so this is the
/// one refusal of the Save button that nothing about the search can lift. A
/// function rather than a second fixture, because the two-hop capture needs
/// the same surgery and the line is matched rather than spelled - a literal
/// would silently stop matching if a fixture's frequency changed.
String withoutFrequency(String capture) =>
    capture.replaceFirst(_frequencyLine, '');

final _frequencyLine = RegExp(r'^Frequency: .*\r?\n', multiLine: true);

/// [seedCaptureFixture] with no frequency.
final seedCaptureNoFrequency = withoutFrequency(seedCaptureFixture);

/// A two-hop capture: the parser's minimum, and below the confidence line.
///
/// The only way to reach [SeedSaveBlock.lowConfidence] since #288 - the window
/// ladder stopped offering sub-confident windows of a longer capture, so a real
/// two-hop file is what is left.
const seedCaptureTwoHops = '''
Filetype: Flipper SubGhz Seed Capture
Version: 1
Manufacturer: Genius
Frequency: 433920000
Fix: A0DC9330
Hops: 2
Hop: 29389EF7
Hop: 40101499
''';

/// A Flipper holding a capture folder and a Sub-GHz folder.
class SeedFakeClient implements FlipperClient {
  /// What the capture folder holds, by file name.
  final folder = <String, String>{};

  /// Paths a stat should answer for, i.e. files already on the device.
  final existing = <String>{};

  /// What the write pump delivered, by path.
  final writes = <String, List<int>>{};

  final calls = <String>[];

  bool connected = true;

  /// Raised instead of answering a list, when set.
  Object? listThrows;

  /// Raised instead of answering a stat, when set. A *free* path is not this -
  /// the firmware refuses the stat, which arrives as
  /// [FlipperRpcStorageNotExistException] and is answered below.
  Object? statThrows;

  /// Raised instead of accepting a write, when set.
  Object? writeThrows;

  /// Runs as each write frame arrives, refused or not - from inside the
  /// operation that sent it, for a test that reads what was in flight then.
  void Function(String path)? onWrite;

  /// Raised instead of accepting a delete, when set.
  Object? deleteThrows;

  /// Connection events the controller listens to.
  ///
  /// Broadcast, like the real one, and never closed: the controller subscribes
  /// for the life of the page so that a binding going dead reaches the widget
  /// tree. [announceLink] is how a test says the link changed.
  final _link = StreamController<FlipperConnectionState>.broadcast();

  @override
  Stream<FlipperConnectionState> get connectionStream => _link.stream;

  /// Pushes a connection event, as a reconnect or a drop would. Only the fact
  /// of an event matters to this page - it re-reads `isAlive` rather than
  /// trusting the payload - so the fields are the minimum the type requires.
  void announceLink() => _link.add(
    FlipperConnectionState(
      mode: FlipperMode.rpc,
      device: null,
      connected: connected,
    ),
  );

  /// Closes the event stream. Not required - the controller cancels its own
  /// subscription in `dispose` - but a test that builds many controllers can
  /// call it to keep the analyzer's close-sinks lint honest.
  void disposeLink() => _link.close();

  @override
  bool get isConnected => connected;

  /// No transport, which is what picks the chunk size and the ping pace. The
  /// write pump reads it before sending anything.
  @override
  Transport? get transport => null;

  /// `storageWriteChunked` asks this inside its own catch, to decide between
  /// rethrowing and restarting the upload. Without it the configured error is
  /// replaced by a `NoSuchMethodError` from `noSuchMethod`, and a test that
  /// names the configured one passes on a different mechanism.
  @override
  bool isLinkDropError(Object e) => false;

  @override
  FlipperSessionBinding bindCurrentSession() => connected
      ? FlipperSessionBinding.to(_fakeDevice)
      : const FlipperSessionBinding.unbound();

  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) => body();

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) body, {
    Duration timeout = const Duration(seconds: 60),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
  }) async {
    await body((frame) async {
      if (!frame.hasStorageWriteRequest()) return;
      final request = frame.storageWriteRequest;
      calls.add('write(${request.path})');
      onWrite?.call(request.path);
      if (writeThrows != null) throw writeThrows!;
      (writes[request.path] ??= <int>[]).addAll(request.file.data);
      existing.add(request.path);
    });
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
    if (request.hasStorageListRequest()) {
      calls.add('list(${request.storageListRequest.path})');
      if (listThrows != null) throw listThrows!;
      return _one(
        Main(
          storageListResponse: ListResponse(
            file: [
              for (final entry in folder.entries)
                fl.File(
                  name: entry.key,
                  type: File_FileType.FILE,
                  size: utf8.encode(entry.value).length,
                ),
            ],
          ),
        ),
        onFrame,
      );
    }
    if (request.hasStorageReadRequest()) {
      final path = request.storageReadRequest.path;
      calls.add('read($path)');
      final body = folder[path.split('/').last];
      if (body == null) throw FlipperRpcStorageNotExistException(Main());
      return _one(
        Main(
          storageReadResponse: ReadResponse(
            file: fl.File(data: utf8.encode(body)),
          ),
        ),
        onFrame,
      );
    }
    if (request.hasStorageStatRequest()) {
      final path = request.storageStatRequest.path;
      calls.add('stat($path)');
      if (statThrows != null) throw statThrows!;
      if (!existing.contains(path)) {
        throw FlipperRpcStorageNotExistException(Main());
      }
      return _one(
        Main(storageStatResponse: StatResponse(file: fl.File(size: 64))),
        onFrame,
      );
    }
    if (request.hasStorageDeleteRequest()) {
      final path = request.storageDeleteRequest.path;
      calls.add('delete($path)');
      if (deleteThrows != null) throw deleteThrows!;
      // Like the firmware: it refuses a delete of a path it does not hold
      // rather than answering an empty success. A fake that quietly succeeded
      // made the already-gone case - which the app hits whenever a row
      // outlives the file it names - untestable.
      if (!folder.containsKey(path.split('/').last) &&
          !existing.contains(path)) {
        throw FlipperRpcStorageNotExistException(Main());
      }
      folder.remove(path.split('/').last);
      return const [];
    }
    calls.add('unexpected ${request.whichContent()}');
    return const [];
  }

  List<Main> _one(Main frame, void Function(Main frame)? onFrame) {
    onFrame?.call(frame);
    return [frame];
  }

  /// Forwarded to [callRpcFrames], keeping the shape of the real one.
  @override
  Future<FlipperRpcBatch<T>> callRpc<T extends GeneratedMessage>(
    Main request,
    T? Function(Main frame) pick, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
  }) async {
    final frames = await callRpcFrames(
      request,
      timeout: timeout,
      priority: priority,
      onFrame: onFrame,
    );
    return FlipperRpcBatch<T>(
      commandId: request.commandId,
      request: request,
      frames: frames,
      items: [for (final frame in frames) ?pick(frame)],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A device for the binding, so [FlipperSessionBinding.isAlive] can be true.
/// The controller reads only that; nothing here looks at the device itself.
class _FakeDiscovered implements DiscoveredDevice {
  @override
  String get id => 'fake';
  @override
  String get name => 'Flipper';
  @override
  DeviceTransport get transport => DeviceTransport.usb;
}

final _fakeDevice = FlipperDevice(
  id: 'fake',
  name: 'Flipper',
  link: FlipperLink.usb,
  source: _FakeDiscovered(),
);

/// The answer the fakes hand back. One spelling, because the three recoverers
/// below carry the same one and a figure changed in two of the three would
/// leave them disagreeing about what the engine said. Nothing asserts on these
/// values - the suites check that a figure is *there* - so the drift would be
/// silent rather than loud, which is the reason to spell it once.
const _answerSeed = 0x546AA44F;
const _answerLrkey = 0x1122334455667788;
const _answerCounter = 0xC;
const _answerFrameHop = 0x29389EF7;

/// An engine that recovers whatever it is handed.
class FoundRecoverer implements FaaccrackRecoverer {
  @override
  Future<SeedResult> recover({
    required SeedManufacturer manufacturer,
    required int fix,
    required List<int> hops,
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) async => seedResult(
    SeedOutcome.found,
    seed: _answerSeed,
    lrkey: _answerLrkey,
    counter: _answerCounter,
    frameHop: _answerFrameHop,
    hopsUsed: hops.length,
  );
}

/// An engine that does not answer until the test lets it.
///
/// For the states that only exist *while* a search runs - the progress bar, the
/// Stop button, `PopScope` refusing a pop, and everything the page must not let
/// happen in that window. A real search in a widget test finishes instantly or
/// not at all, so neither covers them.
class SlowRecoverer implements FaaccrackRecoverer {
  SlowRecoverer._();

  /// A recoverer that blocks until [finish] is called.
  factory SlowRecoverer.gate() => SlowRecoverer._();

  final _gate = Completer<void>();

  /// Lets the search complete, so the test can settle without a pending timer.
  void finish() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<SeedResult> recover({
    required SeedManufacturer manufacturer,
    required int fix,
    required List<int> hops,
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) async {
    await _gate.future;
    return seedResult(SeedOutcome.stopped);
  }
}

/// An engine whose answer `canSave` refuses: a seed it could not verify.
///
/// Carries the figures the real one does. `seedResultIsMeaningful` is true for
/// `unverified`, so `faaccrack_recoverer.dart` copies the seed, the counter,
/// the rebuilt frame and the hop count out of the struct for it exactly as for
/// `found` - and a fake that answered with every field null could not build
/// the state the page's `unverified` handling is about: a seed on screen,
/// backed by too few hops, refused for a reason that is not the hop count.
class UnverifiedRecoverer implements FaaccrackRecoverer {
  /// [frameHop] and [hopsUsed] are settable so a test can drop them: they are
  /// the two figures `found` promises and this outcome does not, and nothing
  /// else can build an answer that exercises the difference.
  ///
  /// The count is stated rather than taken from the window, because "drop it"
  /// and "however many the window carried" cannot both be the default - and a
  /// test whose subject is the hop count reads better saying which one it
  /// means than inheriting it from a fixture two files away.
  UnverifiedRecoverer({
    this.frameHop = _answerFrameHop,
    this.hopsUsed = seedHopsConfident,
  });

  final int? frameHop;
  final int? hopsUsed;

  @override
  Future<SeedResult> recover({
    required SeedManufacturer manufacturer,
    required int fix,
    required List<int> hops,
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) async => seedResult(
    SeedOutcome.unverified,
    seed: _answerSeed,
    lrkey: _answerLrkey,
    counter: _answerCounter,
    // Present and meaningless, which is what the struct holds: the frame was
    // rebuilt, it just did not re-encrypt to the captured hop.
    frameHop: frameHop,
    hopsUsed: hopsUsed,
  );
}

/// An engine that answers `found` with part of the answer missing.
///
/// The real one cannot: the native result struct carries the seed, the rebuilt
/// frame and the hop count as plain integers. So this is the only way to reach
/// `SeedController._answerOrFault` - the state #294 is about, a recovery the
/// app cannot write that used to be announced as a seed anyway.
class IncompleteRecoverer implements FaaccrackRecoverer {
  /// The defaults are the complete answer, so a test names only the field it
  /// drops - and the assert refuses the bare constructor, which would be a
  /// fixture named for incompleteness answering completely.
  IncompleteRecoverer({
    this.seed = _answerSeed,
    this.frameHop = _answerFrameHop,
    this.hopsUsed = seedHopsConfident,
  }) : assert(
         seed == null || frameHop == null || hopsUsed == null,
         'name the field this answer is missing',
       );

  final int? seed;
  final int? frameHop;
  final int? hopsUsed;

  @override
  Future<SeedResult> recover({
    required SeedManufacturer manufacturer,
    required int fix,
    required List<int> hops,
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) async => seedResult(
    SeedOutcome.found,
    seed: seed,
    lrkey: _answerLrkey,
    counter: _answerCounter,
    frameHop: frameHop,
    hopsUsed: hopsUsed,
  );
}

/// The seed page, mounted with everything it reads off the tree.
///
/// Shared because two widget suites need it, which is the rule the header of
/// this file states. The theme is not optional: the page reads the app's
/// colour extension, so a bare `MaterialApp` renders as a null check on a
/// missing theme. The engine is injected because a real search in a widget
/// test comes back `engineUnavailable`, and every case that needs an answer
/// would collapse into that one.
Future<void> mountSeedPage(
  WidgetTester tester,
  SeedFakeClient client, {
  FaaccrackRecoverer? recoverer,
}) async {
  // The page builds its own controller and lists on mount, so the folder has
  // to be there first - unlike the controller tests, which go through a helper.
  if (client.folder.isEmpty) client.folder['one.txt'] = seedCaptureFixture;
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      theme: _seedPageTheme,
      home: SeedPage(client: client, recoverer: recoverer ?? FoundRecoverer()),
    ),
  );
  await tester.pumpAndSettle();
}

/// Built once: a `ThemeData` per test is one construction per test where one
/// for the suite does.
final _seedPageTheme = buildAppTheme(Brightness.dark, const Color(0xFFFF8A00));

/// A controller that has listed the folder and opened one capture in it,
/// through the real device path rather than a debug setter.
Future<SeedController> openedSeedController(
  SeedFakeClient client, {
  FaaccrackRecoverer? recoverer,
  String open = 'one.txt',
}) async {
  if (client.folder.isEmpty) client.folder['one.txt'] = seedCaptureFixture;
  final controller = SeedController(
    client: client,
    recoverer: recoverer ?? FoundRecoverer(),
  );
  await controller.refresh();
  final file = controller.files.firstWhere((f) => f.name == open);
  await controller.open(file);
  expect(controller.capture, isNotNull, reason: 'fixture must parse');
  return controller;
}

/// A controller holding a recovery that `canSave` accepts.
Future<SeedController> saveableSeedController(SeedFakeClient client) async {
  final controller = await openedSeedController(client);
  await controller.search();
  expect(controller.canSave, isTrue, reason: 'fixture must be saveable');
  return controller;
}
