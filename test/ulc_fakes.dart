// A Flipper and an engine for the Ultralight-C recovery tests.
//
// Shared rather than copied, because two suites need the same device: the
// controller tests drive it directly and the page test drives it through the
// widget tree. `test/fake_app_client.dart` records why that is the moment to
// pull one out.
//
// Keyed by full path rather than by basename, unlike `seed_fakes.dart`: this
// feature touches three folders - the challenges, the restore files, and the
// assets folder both key dictionaries live in - and two of them hold files with
// the same name. A fake that
// matched on the last path segment would answer a dictionary read with a
// challenge file.
import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
// Not exported by the package root, and storageWriteChunked reads it off the
// client to size its frames - so a fake has to answer it by name.
import 'package:flipperlib/src/transport/transport.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/pages/tools/ulc/ulc_files.dart';
import 'package:qunleashed/pages/tools/ulc/ulc_recoverer.dart';

import 'fake_device.dart';

/// The challenge file a real USCUID-UL produced, unedited.
///
/// Its nonces really do recover [ulcFixtureKey]; the fixture and the answer
/// were checked against Proxmark3's own implementation. Nothing in this suite
/// runs the search - no native library is loaded under `flutter test` - but
/// using the real pair means a fake that is wired to the wrong field cannot
/// accidentally agree with it.
const ulcFixtureFile = '''
Filetype: Flipper Ultralight-C key recovery
Version: 1
# Ultralight-C counterfeit key recovery. The card's key is ERASED up to the
# number of wiped pages below; these nonces are the only way to recover it.
UID len: 7
UID: 04 15 91 0A 59 96 12
Chip: 2
# USCUID-UL v1
Wiped pages: 4
Challenge 100: 64 D6 D0 AB 1F CF 7A 1F
Challenge 75: AA 10 F8 23 47 58 E0 40
Challenge 50: FC 57 A9 38 D1 1E 14 A3
Challenge 25: F0 E7 AB 12 06 A4 3F 95
Challenge 0: 4E CE 7A A0 52 77 0B B2
''';

const ulcFixtureUid = [0x04, 0x15, 0x91, 0x0A, 0x59, 0x96, 0x12];
const ulcFixtureUidHex = '0415910A599612';
const ulcFixtureName = '$ulcFixtureUidHex.nfc';
const ulcFixturePath = '$ulcRecoveryDir/$ulcFixtureName';

/// The key [ulcFixtureFile]'s nonces recover.
const ulcFixtureKey = [
  0x92, 0x1A, 0xAC, 0x16, 0x54, 0xB8, 0xD8, 0x3A, //
  0x66, 0x9A, 0x90, 0x12, 0xAE, 0x7C, 0x12, 0x22,
];

const ulcFixtureKeyHex = '921AAC1654B8D83A669A9012AE7C1222';

/// The same card with only two pages erased: a collection the firmware has not
/// finished, which has no segment with a single unknown and nothing to search.
String ulcPartialFile() => ulcFixtureFile
    .split('\n')
    .where(
      (l) => !l.startsWith('Challenge 25') && !l.startsWith('Challenge 0:'),
    )
    .map((l) => l.startsWith('Wiped pages:') ? 'Wiped pages: 2' : l)
    .join('\n');

/// A Flipper holding the two Ultralight-C folders and the key dictionaries.
class UlcFakeClient implements FlipperClient {
  /// What the device holds, by full path.
  final files = <String, String>{};

  /// Every RPC, in order, as `verb(path)`. The order is the point in two
  /// places: the restore file must be written before the dictionary, and the
  /// dictionary's backup before the dictionary itself.
  final calls = <String>[];

  /// What the write pump delivered, by path.
  final writes = <String, List<int>>{};

  bool connected = true;

  /// Raised instead of answering a list of this folder, when set.
  final listThrows = <String, Object>{};

  /// Raised instead of accepting a write to this path, when set.
  final writeThrows = <String, Object>{};

  /// Runs as each write frame arrives, refused or not - from inside the
  /// operation that sent it, for a test that reads what was in flight then.
  void Function(String path)? onWrite;

  /// Broadcast, like the real one, and never closed: the controller subscribes
  /// for the life of the page so that a binding going dead reaches the widget
  /// tree.
  final _link = StreamController<FlipperConnectionState>.broadcast();

  @override
  Stream<FlipperConnectionState> get connectionStream => _link.stream;

  /// Pushes a connection event, as a reconnect or a drop would. Only the fact
  /// of an event matters here - the controller re-reads `isAlive` rather than
  /// trusting the payload.
  void announceLink() => _link.add(
    FlipperConnectionState(
      mode: FlipperMode.rpc,
      device: null,
      connected: connected,
    ),
  );

  void disposeLink() => _link.close();

  @override
  bool get isConnected => connected;

  /// No transport, which is what picks the chunk size and the ping pace. The
  /// write pump reads it before sending anything.
  @override
  Transport? get transport => null;

  /// `storageWriteChunked` asks this inside its own catch, to decide between
  /// rethrowing and restarting the upload. Without it a configured error is
  /// replaced by a `NoSuchMethodError`, and a test naming the configured one
  /// passes on a different mechanism.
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
      final boom = writeThrows[request.path];
      if (boom != null) {
        // The file goes first. The firmware opens the target with
        // CREATE_ALWAYS, so the write's first frame truncates it and a failure
        // after that leaves nothing behind - which is the premise the backup
        // copy exists for. Throwing with the old contents still in place let a
        // test "prove" a dictionary was repaired from a file that had never
        // been damaged.
        writes.remove(request.path);
        files.remove(request.path);
        throw boom;
      }
      (writes[request.path] ??= <int>[]).addAll(request.file.data);
      files[request.path] = utf8.decode(writes[request.path]!);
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
      final folder = request.storageListRequest.path;
      calls.add('list($folder)');
      final boom = listThrows[folder];
      if (boom != null) throw boom;
      final names = files.keys
          .where((path) => path.startsWith('$folder/'))
          .map((path) => path.substring(folder.length + 1))
          // Only direct children, which is what the firmware's own list
          // answers for a folder.
          .where((name) => !name.contains('/'));
      if (names.isEmpty) throw FlipperRpcStorageNotExistException(Main());
      return _one(
        Main(
          storageListResponse: ListResponse(
            file: [
              for (final name in names)
                fl.File(
                  name: name,
                  type: File_FileType.FILE,
                  size: utf8.encode(files['$folder/$name']!).length,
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
      final body = files[path];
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
    if (request.hasStorageDeleteRequest()) {
      final path = request.storageDeleteRequest.path;
      calls.add('delete($path)');
      // Like the firmware: it refuses a delete of a path it does not hold
      // rather than answering an empty success.
      if (!files.containsKey(path)) {
        throw FlipperRpcStorageNotExistException(Main());
      }
      files.remove(path);
      return const [];
    }
    if (request.hasSystemPingRequest()) {
      // storageWriteChunked paces a non-BLE transport with a ping every 16
      // frames.
      return _one(Main(systemPingResponse: PingResponse()), onFrame);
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
/// From `fake_device.dart`, which exists so this is not written a third time
/// against a submodule signature.
final _fakeDevice = flipperDevice('fake', 'Flipper');

/// An engine that answers [outcome], reporting segments on the way if it found
/// one.
///
/// The segments are reported in the order the real one does - the walk runs
/// from the most-erased nonce backwards - because a page that showed them
/// appearing in index order would look right against a fake that also did.
class FakeUlcRecoverer implements UlcRecoverer {
  FakeUlcRecoverer({
    this.outcome = UlcOutcome.found,
    this.lfsr = UlcLfsr.mifareClassic,
    this.key = ulcFixtureKey,
    this.stopAfterSegments,
  });

  final UlcOutcome outcome;
  final UlcLfsr lfsr;
  final List<int> key;

  /// Stops after this many *newly found* segments, as a run the user
  /// interrupted does. The outcome is then [UlcOutcome.stopped] whatever
  /// [outcome] says - and a second call reports the next few, so one of these
  /// drives both halves of a resume.
  final int? stopAfterSegments;

  /// What the last call was handed as already-found, so a test can check that
  /// a resumed run is told what the first one got.
  List<List<int>?>? lastFound;

  /// How many times a search has been asked for.
  int calls = 0;

  @override
  UlcLfsr detectLfsr(List<int> erasedNonce) => lfsr;

  @override
  Future<UlcRecovery> recover({
    required UlcChallenges challenges,
    List<List<int>?>? found,
    void Function(UlcProgress progress)? onProgress,
    void Function(int segment, List<int> bytes)? onSegment,
    bool Function()? isCancelled,
  }) async {
    calls++;
    lastFound = found == null ? null : List.of(found);

    final limit = stopAfterSegments;
    var reported = 0;

    for (var step = 0; step < ulcStepOrder.length; step++) {
      final segment = ulcSegmentForWiped[ulcStepOrder[step]];
      if (found != null && found.length > segment && found[segment] != null) {
        continue;
      }
      // Per call, not per recovery: that is what a user pressing Stop does, and
      // it is what lets one fake drive both halves of a resume.
      if (limit != null && reported >= limit) {
        return (
          outcome: UlcOutcome.stopped,
          key: null,
          lfsr: lfsr,
          failedStep: null,
        );
      }
      if (outcome != UlcOutcome.found) {
        return (
          outcome: outcome,
          key: null,
          lfsr: lfsr,
          failedStep: outcome == UlcOutcome.nothingMatched ? step : null,
        );
      }
      onProgress?.call((
        step: step,
        segment: segment,
        stepFraction: 0.5,
        overall: (step + 0.5) / ulcStepOrder.length,
        threads: 8,
      ));
      onSegment?.call(
        segment,
        key.sublist(
          segment * ulcSegmentBytes,
          segment * ulcSegmentBytes + ulcSegmentBytes,
        ),
      );
      reported++;
    }
    // The same classification the real one does at the same point: an all-zero
    // key is not an answer about the card, so it does not come back as `found`.
    // A fake that skipped this would let the controller be tested against a
    // shape the engine cannot produce.
    if (key.every((byte) => byte == 0)) {
      return (
        outcome: UlcOutcome.zeroKey,
        key: null,
        lfsr: lfsr,
        failedStep: null,
      );
    }
    return (outcome: outcome, key: key, lfsr: lfsr, failedStep: null);
  }
}

/// A search that hands control back, so a test can act while one is running.
///
/// [FakeUlcRecoverer] reports everything and returns before the caller can do
/// anything, which is why a controller test written against it cannot see the
/// states that only exist mid-run: progress arriving, Stop being asked for, an
/// isolate dying. Those three are where the live-run surface actually lives.
///
/// Not a delay. A test that pumps a fixed duration passes or fails on timing.
class GatedUlcRecoverer implements UlcRecoverer {
  GatedUlcRecoverer({this.lfsr = UlcLfsr.mifareClassic});

  final UlcLfsr lfsr;

  final _running = Completer<UlcRecovery>();
  final _started = Completer<void>();

  void Function(UlcProgress progress)? _onProgress;
  void Function(int segment, List<int> bytes)? _onSegment;
  bool Function()? _isCancelled;

  /// Completes once [recover] has been entered and the callbacks are wired.
  Future<void> get started => _started.future;

  /// What the caller's `isCancelled` answers right now - the question the real
  /// engine asks on a 200 ms timer, and the only way a Stop reaches it.
  bool askCancelled() => _isCancelled?.call() ?? false;

  void emitProgress(int step, double stepFraction, {int threads = 8}) =>
      _onProgress?.call((
        step: step,
        segment: ulcSegmentForWiped[ulcStepOrder[step]],
        stepFraction: stepFraction,
        overall: (step + stepFraction) / ulcSegments,
        threads: threads,
      ));

  void emitSegment(int step, {List<int> key = ulcFixtureKey}) {
    final segment = ulcSegmentForWiped[ulcStepOrder[step]];
    _onSegment?.call(
      segment,
      key.sublist(
        segment * ulcSegmentBytes,
        segment * ulcSegmentBytes + ulcSegmentBytes,
      ),
    );
  }

  void finish(UlcRecovery recovery) => _running.complete(recovery);

  void finishFound([List<int> key = ulcFixtureKey]) => finish((
    outcome: UlcOutcome.found,
    key: key,
    lfsr: lfsr,
    failedStep: null,
  ));

  void finishStopped() => finish((
    outcome: UlcOutcome.stopped,
    key: null,
    lfsr: lfsr,
    failedStep: null,
  ));

  void finishNothingMatched(int failedStep) => finish((
    outcome: UlcOutcome.nothingMatched,
    key: null,
    lfsr: lfsr,
    failedStep: failedStep,
  ));

  /// Fails the way an isolate that died without a result does, which is the one
  /// path the controller's `catch` exists for.
  void throwFromSearch([Object error = 'the isolate died']) =>
      _running.completeError(error);

  @override
  UlcLfsr detectLfsr(List<int> erasedNonce) => lfsr;

  @override
  Future<UlcRecovery> recover({
    required UlcChallenges challenges,
    List<List<int>?>? found,
    void Function(UlcProgress progress)? onProgress,
    void Function(int segment, List<int> bytes)? onSegment,
    bool Function()? isCancelled,
  }) {
    lastFound = found == null ? null : List.of(found);
    _onProgress = onProgress;
    _onSegment = onSegment;
    _isCancelled = isCancelled;
    // Not `async`: the callbacks have to be wired before the first await point
    // the caller reaches, or a test that emits immediately emits into nothing.
    if (!_started.isCompleted) _started.complete();
    return _running.future;
  }

  /// What the last call was handed as already-found.
  List<List<int>?>? lastFound;
}
