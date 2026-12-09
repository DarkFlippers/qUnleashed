import 'dart:async';
import 'dart:io' as io;

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flipperlib/flipperlib.dart' as fl show File;
// Not exported by the package root, and storageWriteChunked reads it off the
// client to size its frames, so a fake has to answer it by name.
import 'package:flipperlib/src/transport/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:protobuf/protobuf.dart' show GeneratedMessage;
import 'package:qunleashed/pages/archive/browser/controller.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'fake_device.dart';

/// Why an operation in the file manager failed, and how long that survives.
///
/// Every operation here already returns a bool, and the page already shows a
/// toast for it - "Delete failed", "Rename failed". What the toast could not
/// carry was the reason, because the only field holding it was `error`, and
/// `refresh()` nulls that. A refresh is the first thing that follows an
/// operation, so the page read the field after the one call guaranteed to
/// have emptied it. #110.
class _RefusingFlipper implements FlipperClient {
  /// Raised instead of answering anything but a listing, when set.
  Object? refuses;

  /// Raised instead of answering a listing, when set.
  Object? listRefuses;

  /// Runs as a write reaches the Flipper, refused or not - the one moment a
  /// case can read what the app thinks is in flight.
  void Function()? onWrite;

  @override
  bool get isConnected => true;

  /// Whether the Flipper a transfer is bound to is still there.
  bool alive = true;

  /// Whether, not being there, it is on its way back - an automatic
  /// reconnect.
  bool connecting = false;

  @override
  FlipperSessionBinding bindCurrentSession() => alive || connecting
      ? FlipperSessionBinding.to(
          flipperDevice('A', 'Flipper'),
          connecting: !alive,
        )
      : const FlipperSessionBinding.unbound();

  /// What a listing of each folder answers with; an empty folder otherwise.
  Map<String, List<fl.File>> tree = {};

  /// Paths a delete was asked for, refused or not.
  final deletes = <String>[];

  /// Reads asked for, refused or not.
  var reads = 0;

  /// Whether a wait for the session sees the Flipper come back, after
  /// [comeBackAfter]: alive, refusing nothing - or only [refusesOnReturn],
  /// once. Otherwise the wait runs its whole timeout out, or [waitEndsAfter]
  /// when set, as a wait does that a disconnect on the active session ends -
  /// another Flipper's, or a superseded connect's.
  bool comesBack = false;
  Duration comeBackAfter = Duration.zero;
  Object? refusesOnReturn;
  Duration? waitEndsAfter;

  /// Raised instead of taking the next write, once.
  Object? _refusesOnce;

  /// How long a write that is taken takes.
  Duration writeTakes = Duration.zero;

  /// How long a write takes to be refused, as a real one does that waited
  /// for a reconnect inside flipperlib first.
  Duration refuseTakes = Duration.zero;

  /// Runs as a wait for the session begins.
  void Function()? onWait;

  /// The timeout of every wait for the session, in order.
  final waits = <Duration>[];

  @override
  Future<bool> waitForRpcSession(Duration timeout) async {
    waits.add(timeout);
    onWait?.call();
    if (!comesBack) {
      await Future<void>.delayed(waitEndsAfter ?? timeout);
      return false;
    }
    await Future<void>.delayed(comeBackAfter);
    alive = true;
    connecting = false;
    refuses = null;
    _refusesOnce = refusesOnReturn;
    return true;
  }

  @override
  bool get isRpcReady => true;

  @override
  FlipperMode get mode => FlipperMode.rpc;

  /// A client with no transport is the state the app is in before a link
  /// comes up, and the only thing an upload reads it for is a frame size.
  @override
  Transport? get transport => null;

  @override
  bool isLinkDropError(Object e) => false;

  @override
  Future<T> runTask<T>(
    FlipperRequestPriority priority,
    Future<T> Function() body,
  ) => body();

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame) sendFrame) send, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    bool retainFrames = true,
    bool interleavable = false,
  }) async {
    onWrite?.call();
    if (refuses != null) {
      await Future<void>.delayed(refuseTakes);
      throw refuses!;
    }
    final once = _refusesOnce;
    if (once != null) {
      _refusesOnce = null;
      throw once;
    }
    await Future<void>.delayed(writeTakes);
    await send((_) async {});
    return const [];
  }

  List<Main> _framesFor(Main request) {
    if (request.hasStorageListRequest()) {
      if (listRefuses != null) throw listRefuses!;
      final files = tree[request.storageListRequest.path] ?? const [];
      return [Main(storageListResponse: ListResponse()..file.addAll(files))];
    }
    if (request.hasStorageDeleteRequest()) {
      deletes.add(request.storageDeleteRequest.path);
    }
    if (request.hasStorageReadRequest()) reads++;
    if (refuses != null) throw refuses!;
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

  late _RefusingFlipper client;
  late FileManagerController ctrl;

  setUp(() {
    client = _RefusingFlipper();
    ctrl = FileManagerController(client: client, initialPath: '/ext');
    addTearDown(ctrl.dispose);
  });

  group('the reason an operation failed', () {
    test('is what the device said', () async {
      client.refuses = StateError('ERROR_STORAGE_DENIED');

      expect(await ctrl.delete('/ext/keep.sub'), isFalse);
      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
    });

    // The bug itself: a refresh is the first thing that follows an operation,
    // so a reason the refresh clears is one the page can never read.
    test('survives the refresh that follows the operation', () async {
      client.refuses = StateError('ERROR_STORAGE_DENIED');
      await ctrl.delete('/ext/keep.sub');

      await ctrl.refresh();

      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
    });

    test('is replaced by the next failure, not added to', () async {
      client.refuses = StateError('ERROR_STORAGE_DENIED');
      await ctrl.delete('/ext/keep.sub');
      client.refuses = StateError('ERROR_STORAGE_NOT_READY');

      await ctrl.rename('/ext/a.sub', '/ext/b.sub');

      expect(ctrl.lastFailure, contains('ERROR_STORAGE_NOT_READY'));
      expect(ctrl.lastFailure, isNot(contains('DENIED')));
    });

    test('is nothing at all until something fails', () {
      expect(ctrl.lastFailure, isNull);
    });

    test('is not set by an operation that worked', () async {
      expect(await ctrl.delete('/ext/keep.sub'), isTrue);
      expect(ctrl.lastFailure, isNull);
    });
  });

  group('the listing error', () {
    // Unchanged, and deliberately the other way round: it describes what is
    // on screen now, so the next listing is meant to replace it.
    test('is still cleared by a refresh', () async {
      client.listRefuses = StateError('ERROR_STORAGE_NOT_READY');
      await ctrl.refresh();
      expect(ctrl.error, isNotNull);

      client.listRefuses = null;
      await ctrl.refresh();

      expect(ctrl.error, isNull);
    });

    // A listing that fails is not something the user asked for, and the panel
    // renders it for as long as it applies. Letting it through here would put
    // a stale reason on the next delete the user is told about.
    test('is not the reason an operation gets blamed for', () async {
      client.listRefuses = StateError('ERROR_STORAGE_NOT_READY');

      await ctrl.refresh();

      expect(ctrl.error, contains('ERROR_STORAGE_NOT_READY'));
      expect(ctrl.lastFailure, isNull);
    });
  });

  // The path the issue named: the page reads the reason, then refreshes, then
  // renders "Upload failed for 1 file(s): {reason}".
  group('an upload the device refused', () {
    test('still has its reason after the listing is rebuilt', () async {
      client.refuses = StateError('ERROR_STORAGE_FULL');

      expect(await ctrl.writeBytes('/ext/big.bin', const [1, 2, 3]), isFalse);
      final reason = ctrl.lastFailure;
      await ctrl.refresh();

      expect(reason, contains('ERROR_STORAGE_FULL'));
      expect(ctrl.lastFailure, reason);
      expect(ctrl.error, isNull, reason: 'which is why it could not be this');
    });
  });

  // Every file after a lost Flipper failed the same way, and each one only
  // after the thirty seconds the write waits for a reconnect: hours for a
  // folder. A failure with the Flipper gone now ends the batch. #615.
  group('a batch', () {
    late List<String> paths;
    var writes = 0;

    setUp(() {
      final local = io.Directory.systemTemp.createTempSync('fm_batch');
      addTearDown(() => local.deleteSync(recursive: true));
      paths = [
        for (final name in ['a.sub', 'b.sub', 'c.sub'])
          (io.File(
            '${local.path}${io.Platform.pathSeparator}$name',
          )..writeAsStringSync(name)).path,
      ];
      writes = 0;
      client.onWrite = () => writes++;
    });

    test('stops at a file that failed with the Flipper gone', () async {
      client.refuses = StateError('Bad state: No active transport');
      client.alive = false;

      final result = await ctrl.uploadLocal(paths);

      expect(writes, 1, reason: 'the files after it were not tried');
      expect(result.failed, 3, reason: 'and are counted as not sent');
      expect(ctrl.lastFailure, l10n.fmTransferDeviceGone);
      expect(client.waits, isEmpty, reason: 'nothing is coming back');
    });

    // The other half: a refusal from a Flipper that is still there - a full
    // card, a denied path - says nothing about the next file.
    test('goes on past a file the Flipper itself refused', () async {
      client.refuses = StateError('ERROR_STORAGE_DENIED');

      final result = await ctrl.uploadLocal(paths);

      expect(writes, 3);
      expect(result.failed, 3);
      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
      expect(client.waits, isEmpty, reason: 'it never went anywhere');
    });

    // An automatic reconnect reads as not alive too, and the Flipper is back
    // a second later: a batch that stopped on `isAlive` alone would count
    // every file after a BLE drop as failed. The file it was on goes again.
    // A real write waits for the session inside flipperlib first; this fake's
    // does not, since its drop is not a link drop, so it stands in for a read
    // here - the download case below is the read itself.
    test(
      'sends a file again once its Flipper is back from a reconnect',
      () async {
        client
          ..refuses = StateError('Bad state: No active transport')
          ..alive = false
          ..connecting = true
          ..comesBack = true;
        // What the case stands on: a binding that is reconnecting, which is
        // neither alive nor gone.
        final binding = client.bindCurrentSession();
        expect(binding.isAlive, isFalse);
        expect(binding.isConnecting, isTrue);

        final result = await ctrl.uploadLocal(paths);

        expect(writes, 4, reason: 'a.sub twice, then b.sub and c.sub');
        expect(result.failed, 0);
        expect(client.waits, [const Duration(seconds: 90)]);
        expect(
          ctrl.lastFailure,
          isNull,
          reason: 'the reason the first try left was taken back with it',
        );
        expect(ctrl.error, isNull);
      },
    );

    // A wait can end before the Flipper is back and before the allowance is
    // spent - a disconnect on the active session ends it, another Flipper's
    // or a superseded connect's - and the Flipper is still reconnecting then.
    // That is not a lost one.
    test('goes on past a wait that ended with its Flipper still '
        'reconnecting', () async {
      client
        ..refuses = StateError('Bad state: No active transport')
        ..alive = false
        ..connecting = true
        ..waitEndsAfter = Duration.zero;

      final result = await ctrl.uploadLocal(paths);

      expect(writes, 3);
      expect(result.failed, 3);
      expect(client.waits, hasLength(3), reason: 'one per file, all short');
      expect(ctrl.lastFailure, isNot(l10n.fmTransferDeviceGone));
    });

    // The allowance counts waiting for the Flipper, not the time a write took
    // to fail: a real one waits up to thirty seconds for the reconnect inside
    // flipperlib first, and that would spend the allowance before any wait.
    test('does not count the time a write took to fail as waiting', () async {
      const allowance = Duration(milliseconds: 300);
      final short = FileManagerController(
        client: client,
        initialPath: '/ext',
        reconnectAllowance: allowance,
      );
      addTearDown(short.dispose);
      client
        ..refuses = StateError('Bad state: No active transport')
        ..alive = false
        ..connecting = true
        ..waitEndsAfter = const Duration(milliseconds: 20)
        ..refuseTakes = const Duration(milliseconds: 150);

      final result = await short.uploadLocal(paths);

      expect(result.failed, 3);
      expect(
        client.waits,
        hasLength(3),
        reason: 'the two failed writes before it would have spent the rest',
      );
      expect(client.waits.last, greaterThan(const Duration(milliseconds: 200)));
      expect(short.lastFailure, isNot(l10n.fmTransferDeviceGone));
    });

    test(
      'reads a file again once its Flipper is back from a reconnect',
      () async {
        final local = io.Directory.systemTemp.createTempSync('fm_down');
        addTearDown(() => local.deleteSync(recursive: true));
        client
          ..refuses = StateError('Bad state: No active transport')
          ..alive = false
          ..connecting = true
          ..comesBack = true;

        final failed = await ctrl.downloadEntriesTo([
          for (final name in ['a.sub', 'b.sub', 'c.sub'])
            RemoteEntry(name: name, size: 0, isDir: false),
        ], destDir: local.path);

        expect(client.reads, 4, reason: 'a.sub twice, then b.sub and c.sub');
        expect(failed, 0);
        expect(client.waits, hasLength(1));
        expect(ctrl.lastFailure, isNull);
      },
    );

    // The retry's own failure is the one to show: taking the first try's
    // reason back must not take this one with it - not even when it reads the
    // same, as it does when the link drops again under the retry.
    test('says why a file failed again once its Flipper was back', () async {
      client
        ..refuses = StateError('Bad state: No active transport')
        ..alive = false
        ..connecting = true
        ..comesBack = true
        ..refusesOnReturn = StateError('Bad state: No active transport');

      final result = await ctrl.uploadLocal(paths);

      expect(writes, 4, reason: 'a.sub twice, then b.sub and c.sub');
      expect(result.failed, 1, reason: 'a.sub, counted once');
      expect(ctrl.lastFailure, contains('No active transport'));
    });

    // The allowance is for one reconnect. A batch whose link drops twice,
    // each time coming back, has the whole of it for the second as well -
    // and the time spent sending between the two is not waiting. Held to a
    // margin, not to the microsecond: the clock runs for a moment around the
    // wait, longer the first time the code is compiled.
    test('starts the allowance afresh once its Flipper is back', () async {
      const allowance = Duration(milliseconds: 100);
      final short = FileManagerController(
        client: client,
        initialPath: '/ext',
        reconnectAllowance: allowance,
      );
      addTearDown(short.dispose);
      client
        ..refuses = StateError('Bad state: No active transport')
        ..alive = false
        ..connecting = true
        ..comesBack = true
        ..comeBackAfter = const Duration(milliseconds: 80)
        ..writeTakes = const Duration(milliseconds: 30)
        ..onWrite = () {
          // c.sub, after a.sub twice and b.sub: the link drops again.
          if (++writes == 4) {
            client
              ..refuses = StateError('Bad state: No active transport')
              ..alive = false
              ..connecting = true;
          }
        };

      final result = await short.uploadLocal(paths);

      expect(writes, 5);
      expect(result.failed, 0);
      expect(client.waits, hasLength(2));
      expect(client.waits.first, allowance);
      expect(
        client.waits.last,
        greaterThan(allowance - const Duration(milliseconds: 10)),
        reason:
            'not the 20 ms the first reconnect left, nor less the 30 ms '
            'b.sub took to send',
      );
    });

    // The wait follows the active session, so a bound Flipper that is not the
    // active one comes back unseen. It is asked once the wait ends, the file
    // goes again, and the next reconnect has an allowance of its own.
    test('finds its Flipper back when the wait could not see it', () async {
      const allowance = Duration(milliseconds: 100);
      final short = FileManagerController(
        client: client,
        initialPath: '/ext',
        reconnectAllowance: allowance,
      );
      addTearDown(short.dispose);
      client
        ..refuses = StateError('Bad state: No active transport')
        ..alive = false
        ..connecting = true
        ..onWait = () {
          Timer(const Duration(milliseconds: 20), () {
            client
              ..alive = true
              ..connecting = false
              ..refuses = null;
          });
        }
        ..onWrite = () {
          // b.sub, after a.sub twice: the link drops again, and this time the
          // wait sees it come back.
          if (++writes == 3) {
            client
              ..refuses = StateError('Bad state: No active transport')
              ..alive = false
              ..connecting = true
              ..onWait = null
              ..comesBack = true;
          }
        };

      final result = await short.uploadLocal(paths);

      expect(writes, 5, reason: 'a.sub and b.sub twice each, then c.sub');
      expect(result.failed, 0);
      expect(client.waits, hasLength(2));
      expect(short.lastFailure, isNot(l10n.fmTransferDeviceGone));
    });

    // Something else can fail while the batch waits - a folder made, a
    // listing - and its reason is newer than the first try's. Taking the
    // first try's back must leave it.
    test('keeps a reason something else left during the wait', () async {
      Future<bool>? making;
      client
        ..refuses = StateError('Bad state: No active transport')
        ..alive = false
        ..connecting = true
        ..comesBack = true
        ..comeBackAfter = const Duration(milliseconds: 20)
        ..onWait = () {
          client.refuses = StateError('ERROR_STORAGE_DENIED');
          making = ctrl.mkdir('x');
        };

      final result = await ctrl.uploadLocal(paths);
      await making;

      expect(result.failed, 0);
      expect(ctrl.lastFailure, contains('ERROR_STORAGE_DENIED'));
      expect(ctrl.error, contains('ERROR_STORAGE_DENIED'));
    });

    // A cancel is what a frozen progress bar draws, and the wait is where it
    // freezes. It lands at once, and the batch ends cancelled rather than
    // waiting the allowance out or ending as a failure. On the last file,
    // because no file after it is left to notice the cancel.
    test('takes a cancel during the wait at once', () async {
      client
        ..waitEndsAfter = const Duration(seconds: 5)
        ..onWait = ctrl.cancelTransfer
        ..onWrite = () {
          if (++writes == 3) {
            client
              ..refuses = StateError('Bad state: No active transport')
              ..alive = false
              ..connecting = true;
          }
        };

      await expectLater(
        ctrl.uploadLocal(paths).timeout(const Duration(seconds: 1)),
        throwsA(isA<FlipperWriteCancelledException>()),
      );
      expect(writes, 3, reason: 'nothing is tried again after it');
    });

    // A reconnect can stay in progress without end, and a wait per file would
    // cost the whole allowance for every file left.
    test('stops once its Flipper has been reconnecting for the whole '
        'allowance', () async {
      final impatient = FileManagerController(
        client: client,
        initialPath: '/ext',
        reconnectAllowance: const Duration(milliseconds: 20),
      );
      addTearDown(impatient.dispose);
      client
        ..refuses = StateError('Bad state: No active transport')
        ..alive = false
        ..connecting = true;

      final result = await impatient.uploadLocal(paths);

      expect(writes, 1);
      expect(result.failed, 3);
      expect(client.waits, hasLength(1), reason: 'one wait, for the batch');
      expect(impatient.lastFailure, l10n.fmTransferDeviceGone);
    });

    // A file the user chose to skip at the conflict question is not a failure
    // because the batch stopped before it.
    test('counts a file the user skipped as skipped when it stops', () async {
      client
        ..tree = {
          '/ext': [fl.File(name: 'c.sub', type: File_FileType.FILE, size: 5)],
        }
        ..refuses = StateError('Bad state: No active transport')
        ..alive = false;

      final result = await ctrl.uploadLocal(
        paths,
        resolve: (_, _, conflicts) async => ConflictResolution(
          choices: [for (final _ in conflicts) const ConflictChoice.skip()],
          skipIdentical: false,
        ),
      );

      expect(writes, 1);
      expect(result.failed, 2, reason: 'b.sub, and a.sub itself');
      expect(result.files, 2, reason: 'c.sub was never going to be sent');
    });

    // A folder copied in full before the Flipper went is left where it was:
    // its delete would only fail on the dead link and put that error in place
    // of the reason the batch stopped.
    test('a move that stops deletes no folder, and keeps its reason', () async {
      client.tree = {
        '/ext/src/X': [fl.File(name: 'x.sub', type: File_FileType.FILE)],
        '/ext/src/Y': [fl.File(name: 'y.sub', type: File_FileType.FILE)],
      };
      client.onWrite = () {
        if (++writes == 2) {
          client
            ..refuses = StateError('Bad state: No active transport')
            ..alive = false;
        }
      };

      final failures = await ctrl.copyInto([
        (path: '/ext/src/X', isDir: true, size: 0),
        (path: '/ext/src/Y', isDir: true, size: 0),
      ], move: true);

      expect(writes, 2, reason: 'x.sub went over, y.sub was the one refused');
      expect(client.deletes, [
        '/ext/src/X/x.sub',
      ], reason: 'the file moved before the Flipper went, and no folder');
      expect(failures, 2, reason: 'neither folder was moved in full');
      expect(ctrl.lastFailure, l10n.fmTransferDeviceGone);
    });
  });

  // The app's own update closes the app, so it asks first while a transfer is
  // out (#549). Read from inside the write, because a count taken only once
  // the transfer has ended is empty with the counting gone too.
  group('a transfer, to the update that would stop it', () {
    test('counts as a file transfer while it runs', () async {
      final during = <List<FlipperWork>>[];
      client.onWrite = () => during.add(client.activity.running);

      expect(await ctrl.writeBytes('/ext/big.bin', const [1, 2, 3]), isTrue);

      expect(
        during,
        [
          [FlipperWork.fileTransfer],
        ],
        reason: 'the write has to reach the Flipper for this to mean anything',
      );
      expect(client.activity.running, isEmpty);
    });

    test('stops counting once a refused one has ended', () async {
      final during = <List<FlipperWork>>[];
      client
        ..refuses = StateError('ERROR_STORAGE_FULL')
        ..onWrite = () => during.add(client.activity.running);

      expect(await ctrl.writeBytes('/ext/big.bin', const [1, 2, 3]), isFalse);

      expect(during, [
        [FlipperWork.fileTransfer],
      ]);
      expect(client.activity.running, isEmpty);
    });
  });
}
