import 'dart:async';
import 'dart:convert';
import 'dart:io' show sleep;
import 'dart:typed_data';

import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_recoverer.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';
import 'package:qunleashed/pages/tools/mifare/hardnested_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/known_key_filter.dart';
import 'package:qunleashed/pages/tools/mifare/recover_controller.dart';
import 'package:qunleashed/pages/tools/mifare/cuid_dict_format.dart';
import 'package:qunleashed/pages/tools/mifare/nested_models.dart';
import 'package:qunleashed/pages/tools/mifare/nested_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/recover_models.dart';
import 'package:qunleashed/pages/tools/mifare/static_encrypted_recoverer.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart';
import 'kept_lines.dart';

/// Which answer "Recover MIFARE Keys" gives before it cracks anything.
///
/// The controller takes its collaborators as parameters already, so it needed
/// no seam.
/// It had no tests anyway, and this is the half a user meets first: four ways
/// a run can end before a single nonce is read, and they are four different
/// things to tell someone holding a Flipper.
///
/// The cracking itself is not here. The four recoverers are injected the same
/// way and want their own files; what is pinned here is the state machine
/// around them.
class FakeRecoverClient with FlipperRpcFake {
  bool connected = true;

  /// The files on this Flipper, by path, with their sizes. A stat of any other
  /// path is refused, which is how the firmware says that there is no such file.
  final sizes = <String, int>{};

  /// The paths a stat asked for, in order.
  final asked = <String>[];

  /// Runs before a stat is answered, for a test in which it is not.
  void Function(String path)? onStat;

  @override
  bool isLinkDropError(Object e) => e is LinkDropped;

  @override
  bool get isConnected => connected;

  /// Every RPC but the stat refuses. Enough for the cases here, which are all
  /// about a run that ends before any nonce is parsed.
  @override
  List<Main> framesFor(Main request) {
    if (request.hasStorageStatRequest()) {
      final path = request.storageStatRequest.path;
      asked.add(path);
      onStat?.call(path);
      final size = sizes[path];
      if (size == null) throw FlipperRpcStorageNotExistException(Main());
      return [
        Main(
          storageStatResponse: StatResponse(file: File(size: size)),
        ),
      ];
    }
    throw StateError('not served: ${request.whichContent().name}');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  _unitAccountingGroup();
  _stopGroup();
  _activityGroup();
  late FakeRecoverClient client;

  RecoverController build() {
    final controller = RecoverController(client: client);
    addTearDown(controller.dispose);
    return controller;
  }

  setUp(() => client = FakeRecoverClient());

  RecoverErrorType? errorOf(RecoverController c) =>
      c.state is RecoverError ? (c.state as RecoverError).errorType : null;

  test('starts out saying there is no Flipper', () {
    expect(errorOf(build()), RecoverErrorType.flipperConnection);
  });

  group('a run that cannot begin', () {
    test('says so when nothing is connected', () async {
      client.connected = false;

      final controller = build();
      await controller.start();

      expect(errorOf(controller), RecoverErrorType.flipperConnection);
      expect(controller.running, isFalse);
    });

    // Nobody said that the logs are not there, so the run may not say it
    // either: "no logs found" sends the user off to collect nonces that are on
    // the card already. #825
    for (final log in [pathNonceLog, pathNestedLog]) {
      group('because nothing answered for $log', () {
        test('is a storage problem while the Flipper is connected', () async {
          for (final failure in [
            TimeoutException('no answer'),
            FlipperRpcStorageNotReadyException(Main()),
          ]) {
            recordKeptLines();
            client.onStat = (path) => path == log ? throw failure : null;

            final controller = build();
            await controller.start();

            expect(errorOf(controller), RecoverErrorType.readWrite);
            expect(keptAbout('[Recover] could not look for'), isNotEmpty);
          }
        });

        // A fault is noticed before the session stops counting as connected,
        // and with two Flippers `isConnected` is about the other one.
        test('is a connection problem when the link dropped', () async {
          client.onStat = (path) => path == log ? throw LinkDropped() : null;

          final controller = build();
          await controller.start();

          expect(errorOf(controller), RecoverErrorType.flipperConnection);
        });

        test('is a connection problem once it is gone', () async {
          client.onStat = (path) {
            if (path != log) return;
            client.connected = false;
            throw StateError('link went away');
          };

          final controller = build();
          await controller.start();

          expect(errorOf(controller), RecoverErrorType.flipperConnection);
        });
      });
    }

    // Neither log on the card's Flipper means the user has not read a card
    // yet, which is a different sentence from anything having gone wrong.
    test(
      'says there is nothing to work from when neither log is there',
      () async {
        final controller = build();
        await controller.start();

        expect(errorOf(controller), RecoverErrorType.notFoundFile);
        // One question for each, and a size answers it: the md5 this used to
        // ask for has the Flipper read the whole log.
        expect(client.asked, [pathNonceLog, pathNestedLog]);
      },
    );

    // The log was confirmed to exist a moment earlier, so a read that fails
    // now is a read error. Proceeding as though the file were empty would put
    // every key it held under a success screen.
    test('is a read error when a log is there and will not come off', () async {
      recordKeptLines();
      client.sizes[pathNonceLog] = 40;

      final controller = build();
      await controller.start();

      expect(errorOf(controller), RecoverErrorType.readWrite);
      expect(keptAbout('[Recover] download failed'), isNotEmpty);
    });

    test('and the same for the tag log', () async {
      recordKeptLines();
      client.sizes[pathNestedLog] = 40;

      final controller = build();
      await controller.start();

      expect(errorOf(controller), RecoverErrorType.readWrite);
      expect(keptAbout('[Recover] download failed'), isNotEmpty);
    });
  });

  // The bar covers both logs, so the second does not send it back to zero.
  test('downloading counts both logs as one', () async {
    client =
        FakeUploadClient(
            '',
            byPath: {pathNonceLog: 'x' * 30, pathNestedLog: 'y' * 10},
          )
          // Past ProgressThrottle's floor, which is wall-clock: without it only
          // the final 1.0 is left, whatever the first log reports.
          ..onReadFrame = () => sleep(const Duration(milliseconds: 160));
    final seen = <double>[];
    final controller = build();
    controller.addListener(() {
      if (controller.state case RecoverDownloading(:final progress?)) {
        seen.add(progress);
      }
    });

    await controller.start();

    expect(seen, [0.75, 1.0]);
  });

  group('while a run is going', () {
    // Counted, not inferred from the end state: two runs that both fail the
    // same way leave the controller looking exactly like one that did.
    test('a second start does not start a second run', () async {
      final controller = build();

      await Future.wait([controller.start(), controller.start()]);

      expect(client.asked, [pathNonceLog, pathNestedLog]);
      expect(controller.running, isFalse);
    });

    test('it is not running once it has ended', () async {
      final controller = build();

      await controller.start();

      expect(controller.running, isFalse);
    });
  });

  // A dictionary is tens of thousands of entries, and over BLE that is minutes
  // during which every other readout on the page holds still. The run that
  // produced the report behind this had two sector keys sharing a nonce, so the
  // cross-filter reduced nothing and the file was 1.64 MB.
  group('writing a candidate dictionary', () {
    const log =
        'Sec 3 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111 dist 0\n'
        'Sec 3 key B cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111 dist 0\n';

    late FakeUploadClient upload;

    RecoverController buildWithDicts(List<StaticCandidateDict> dicts) {
      final controller = RecoverController(
        client: upload,
        staticRecoverer: FakeStaticRecoverer(dicts),
      );
      addTearDown(controller.dispose);
      return controller;
    }

    setUp(() {
      upload = FakeUploadClient(log);
      // ProgressThrottle's floor is wall-clock. With no delay a run finishes
      // inside one window and the only report that survives is the final 1.0,
      // which every wiring passes - including a wrong one.
      upload.frameDelay = const Duration(milliseconds: 60);
    });

    test('says how far along it is', () async {
      final seen = <double>[];
      final controller = buildWithDicts([dictOf(0xe37aa759, 400)]);
      controller.addListener(() {
        final state = controller.state;
        if (state is RecoverUploading && state.progress != null) {
          seen.add(state.progress!);
        }
      });

      await controller.start();

      expect(
        seen.any((p) => p > 0 && p < 1),
        isTrue,
        reason: 'a report only at the end is the frozen readout, not a fix',
      );
      expect(seen.last, 1.0);
    });

    // Scaled across every card, so a second dictionary does not send the bar
    // back to zero. Both halves of the run report against one denominator.
    test('counts both cards as one upload', () async {
      final seen = <double>[];
      final controller = buildWithDicts([
        dictOf(0xe37aa759, 400),
        dictOf(0x11223344, 400),
      ]);
      controller.addListener(() {
        final state = controller.state;
        if (state is RecoverUploading && state.progress != null) {
          seen.add(state.progress!);
        }
      });

      await controller.start();

      expect(seen.any((p) => p > 0 && p < 1), isTrue);
      expect(
        seen,
        orderedEquals(List<double>.from(seen)..sort()),
        reason:
            'a denominator per card sends the bar to 1.0 on the first and '
            'back down on the second. Within a card it may legitimately fall - '
            'a link drop restarts that upload - but nothing drops here.',
      );
    });

    // A card counted in the denominator and never in the numerator leaves the
    // bar short for the rest of the run, and the >= 1.0 shortcut that would
    // have corrected it never fires.
    test('a card whose write fails still counts toward the whole', () async {
      final seen = <double>[];
      upload.refuseWrite = (p) => p.contains('e37aa759');
      final controller = buildWithDicts([
        dictOf(0xe37aa759, 400),
        dictOf(0x11223344, 400),
      ]);
      controller.addListener(() {
        final state = controller.state;
        if (state is RecoverUploading && state.progress != null) {
          seen.add(state.progress!);
        }
      });

      await controller.start();

      expect(seen.last, 1.0, reason: 'the surviving card has to fill the bar');
    });

    // Stop is a pop. Without isCancelled the write runs to completion against a
    // device the user walked away from, reporting to a page that is gone.
    test('stops when the page does', () async {
      // Built without the teardown the others use: this one disposes itself
      // mid-write, and a second dispose throws.
      final controller = RecoverController(
        client: upload,
        staticRecoverer: FakeStaticRecoverer([dictOf(0xe37aa759, 4000)]),
      );
      upload.onFrameSent = (frames) {
        if (frames == 2) controller.dispose();
      };

      await controller.start();

      expect(
        upload.framesSent,
        lessThan(10),
        reason: 'the write should end soon after the page went away',
      );
    });

    // An engine that could not allocate fails the card, and the row says the
    // card failed.
    // Read as zero candidates, it told the user to collect again the nonces
    // that were fine (#578).
    test(
      'a card whose generation threw is a failure, not no candidates',
      () async {
        final controller = buildWithDicts([
          StaticCandidateDict.failed(
            0xe37aa759,
            StateError('static-encrypted could not allocate'),
          ),
        ]);

        await controller.start();

        expect(
          controller.entries
              .where((e) => e.kind == RecoverKind.staticEncrypted)
              .map((e) => e.note),
          [l10n.mfCandidatesFailed],
        );
        expect((controller.state as RecoverSaved).hasFailures, isTrue);
      },
    );
  });

  // Cracking a key the user already has is the largest avoidable cost in a
  // run: the nonce logs are never cleared, so every run re-attacks every nonce
  // ever collected. The expensive paths must not be entered for a key the
  // dictionary already answers.
  group('a key the dictionary already holds', () {
    const log =
        'Sec 3 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111 dist 0\n';
    late FakeUploadClient upload;

    setUp(() {
      upload = FakeUploadClient(log);
    });

    test('is recorded without generating any candidates', () async {
      final known = BigInt.parse('A0A1A2A3A4A5', radix: 16);
      final recoverer = FakeStaticRecoverer([dictOf(0xe37aa759, 400)]);
      final controller = RecoverController(
        client: upload,
        staticRecoverer: recoverer,
        knownKeyFilter: (_) => FakeKnownKeys(nested: known),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(
        recoverer.askedAbout,
        0,
        reason: 'the generator must not be asked about a key already known',
      );
      expect(
        controller.entries.any((e) => e.key == 'A0A1A2A3A4A5'),
        isTrue,
        reason: 'the key still has to be reported, just not re-derived',
      );
      expect(controller.state, isA<RecoverSaved>());
      expect((controller.state as RecoverSaved).skippedKnown, 1);
    });

    test('still runs the attack when the dictionary does not answer', () async {
      final recoverer = FakeStaticRecoverer([dictOf(0xe37aa759, 400)]);
      final controller = RecoverController(
        client: upload,
        staticRecoverer: recoverer,
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(recoverer.askedAbout, 1);
      expect((controller.state as RecoverSaved).skippedKnown, 0);
    });
  });

  // A failed save is the one error whose work is still in memory. Retrying the
  // whole run would re-download both logs and re-run every attack - a
  // hardnested one among them - to redo a write of a few kilobytes.
  group('retrying a failed save', () {
    const log =
        'Sec 3 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111 dist 0\n';

    test('writes again without redoing the run', () async {
      final upload = FakeUploadClient(log)
        ..refuseWrite = (p) => p == mfClassicKeyDict.user;
      final controller = RecoverController(
        client: upload,
        staticRecoverer: FakeStaticRecoverer([dictOf(0xe37aa759, 50)]),
        // A key for the dictionary, so the write this is all about happens.
        knownKeyFilter: (_) =>
            FakeKnownKeys(nested: BigInt.parse('A0A1A2A3A4A5', radix: 16)),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(
        errorOf(controller),
        RecoverErrorType.saveFailed,
        reason: 'told apart from a plain storage error, because work was done',
      );
      final readsBefore = upload.readPaths.length;
      final entriesBefore = controller.entries.length;

      upload.refuseWrite = null;
      await controller.retrySave();

      expect(controller.state, isA<RecoverSaved>());
      expect(
        upload.readPaths.skip(readsBefore),
        isEmpty,
        reason:
            'nothing is re-read, not even the copy the failed write left behind.'
            ' `load` read all three slots and `_userLines` still holds the full '
            'superset, so the retry repairs the truncated dictionary from '
            'memory - which is the whole reason this controller keeps one '
            'storage for its life rather than building one per save.',
      );
      expect(
        controller.entries,
        hasLength(entriesBefore),
        reason: 'and the results already on screen must survive',
      );
    });

    // The footnote under that error points at the copy, and it is the
    // difference between "tap Retry" and "stop and check the card".
    test('reports whether the previous keys were copied first', () async {
      // The user dictionary has to answer with a *dictionary*, not with the
      // nonce log every other read here is served. The copy is only made when
      // there is something to lose, and `KeyDictStorage` skips a line that is
      // not a key of this dictionary's width - so a fake serving the log leaves
      // the dictionary empty and no copy is made. That is the right behaviour,
      // and it is what this test used to pass in spite of. The key in it is
      // deliberately not the one recovered below: the write-back is skipped
      // when a run finds nothing new, so a dictionary already holding the
      // answer would make the refused write unreachable.
      final upload = FakeUploadClient(
        log,
        byPath: {mfClassicKeyDict.user: '112233445566\n'},
      )..refuseWrite = (p) => p == mfClassicKeyDict.user;
      final controller = RecoverController(
        client: upload,
        staticRecoverer: FakeStaticRecoverer([dictOf(0xe37aa759, 50)]),
        knownKeyFilter: (_) =>
            FakeKnownKeys(nested: BigInt.parse('A0A1A2A3A4A5', radix: 16)),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(errorOf(controller), RecoverErrorType.saveFailed);
      expect(controller.dictBackup, KeyDictBackup.kept);
    });
  });

  // The page can be popped while a run is still in flight - Stop is a pop -
  // and a disposed ChangeNotifier that is notified throws.
  test('a run that outlives the page does not notify it', () async {
    final controller = RecoverController(client: client);
    final run = controller.start();
    controller.dispose();

    await expectLater(run, completes);
  });
}

/// Serves a `.nested.log` and accepts a dictionary write, so a run reaches the
/// one step whose duration a user cannot guess from the work in front of them.
///
/// `storageWriteChunked` is an extension on `FlipperClient`, so declaring one
/// here would do nothing — the real body runs either way. What it goes through
/// is `callRpcFramesMulti`, and that is what this fakes.
class FakeUploadClient extends FakeRecoverClient {
  FakeUploadClient(this.log, {this.byPath = const {}}) {
    final logs = {
      pathNonceLog: byPath[pathNonceLog] ?? '',
      pathNestedLog: byPath[pathNestedLog] ?? log,
    };
    for (final MapEntry(key: path, value: text) in logs.entries) {
      if (text.isNotEmpty) sizes[path] = utf8.encode(text).length;
    }
  }

  /// The tag log, unless [byPath] has one, and what a read of any path that
  /// [byPath] leaves out answers.
  final String log;

  /// Runs before each read frame is handed over, for a test that wants to ask
  /// the run to stop mid-download.
  void Function()? onReadFrame;

  /// Per-path overrides for the device read, for a test that needs the two logs
  /// to differ. Without it every read answers [log], which is fine while only
  /// one log matters but makes a reader nonce impossible to serve - the nested
  /// parser and the mfkey32 parser do not accept each other's format.
  final Map<String, String> byPath;

  /// Frames the real `storageWriteChunked` handed down, counted so a run that
  /// stopped early can be told from one that finished.
  int framesSent = 0;

  /// Every path read off the device, in order. A retry that redid the run would
  /// read the logs and dictionaries again - and the paths say which, where a
  /// count only says how many.
  final List<String> readPaths = [];
  int get reads => readPaths.length;

  /// Runs after each frame, for a test that wants to pull the page away
  /// mid-upload.
  void Function(int framesSoFar)? onFrameSent;

  /// Refuses the writes this answers true for. A predicate rather than a cuid
  /// because the user dictionary's path carries none, and that is the write a
  /// scoped retry has to be able to fail.
  bool Function(String path)? refuseWrite;

  /// Slows each frame so the reports clear `ProgressThrottle`'s 150 ms floor.
  /// Without it a run finishes inside one window and the only report that
  /// survives is the final 1.0 - which every wiring passes, including a wrong
  /// one.
  Duration frameDelay = Duration.zero;

  @override
  List<Main> framesFor(Main request) {
    if (request.hasStorageReadRequest()) {
      readPaths.add(request.storageReadRequest.path);
      final body = byPath[request.storageReadRequest.path] ?? log;
      // storageReadChunked is an extension, so its real body runs over this
      // fake and consults its own isCancelled as each frame is delivered -
      // which is the thing under test. onReadFrame is the test's chance to ask
      // for a stop first.
      onReadFrame?.call();
      return [
        Main()
          ..storageReadResponse = (ReadResponse()
            ..file = (File()..data = utf8.encode(body))),
      ];
    }
    if (request.hasSystemPingRequest()) {
      // storageWriteChunked paces a non-BLE transport with a ping every 16
      // frames. The dictionaries here are shorter than that, but a future one
      // would trip it and fail as a storage error rather than as itself.
      return [Main()..systemPingResponse = PingResponse()];
    }
    // The stat ahead of the download is answered there. Everything else - the
    // delete behind a cancelled write - is best-effort in the caller and
    // refused.
    return super.framesFor(request);
  }

  @override
  Future<List<Main>> callRpcFramesMulti(
    Future<void> Function(Future<void> Function(Main frame)) body, {
    Duration timeout = const Duration(seconds: 60),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
  }) async {
    var refuse = false;
    await body((frame) async {
      if (refuseWrite != null &&
          frame.hasStorageWriteRequest() &&
          refuseWrite!(frame.storageWriteRequest.path)) {
        refuse = true;
        return;
      }
      if (frameDelay > Duration.zero) await Future<void>.delayed(frameDelay);
      framesSent++;
      onFrameSent?.call(framesSent);
    });
    if (refuse) throw StateError('the card refused the write');
    return const [];
  }
}

/// Hands a file over in two halves, the second once [rest] is completed.
class FakeDrainingClient extends FakeUploadClient {
  FakeDrainingClient(super.log);

  final rest = Completer<void>();

  /// Completed when the second half has been handed over.
  final drained = Completer<void>();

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
    if (!request.hasStorageReadRequest()) {
      return super.callRpcFrames(request, onFrame: onFrame);
    }
    final bytes = utf8.encode(log);
    final half = bytes.length ~/ 2;
    onReadFrame?.call();
    onFrame?.call(_part(bytes.sublist(0, half)));
    await rest.future;
    onFrame?.call(_part(bytes.sublist(half)));
    drained.complete();
    return const [];
  }

  static Main _part(List<int> data) => Main(
    storageReadResponse: ReadResponse(file: File(data: data)),
  );
}

/// Answers for whichever keys the test says the dictionary already holds.
class FakeKnownKeys implements KnownKeyFilter {
  FakeKnownKeys({this.nested, this.reader});

  final BigInt? nested;
  final BigInt? reader;
  int disposed = 0;

  @override
  BigInt? nestedMatch({required int cuid, required int nt, required int ks}) =>
      nested;

  @override
  BigInt? readerMatch({
    required int uid,
    required int nt,
    required int nr,
    required int ar,
  }) => reader;

  @override
  void dispose() => disposed++;
}

class FakeStaticRecoverer implements StaticEncryptedRecoverer {
  FakeStaticRecoverer(this.dicts, {this.throws});

  final List<StaticCandidateDict> dicts;

  /// Raised instead of answering, for the run-level failure path.
  final Object? throws;

  /// How many nonces the generator was actually asked about. Zero is the claim
  /// the dedup makes: the expensive path was never entered.
  int askedAbout = 0;

  @override
  Future<List<StaticCandidateDict>> buildCandidateDicts(
    List<NestedNonce> nonces,
  ) async {
    askedAbout += nonces.length;
    if (throws != null) throw throws!;
    return dicts;
  }
}

/// Reports [fractions] in order and then finds nothing, so a test can watch
/// both what reaches the page while the attack runs and what it is left showing
/// once the group is over.
class FakeHardnested implements HardnestedRecoverer {
  FakeHardnested(this.fractions);

  final List<double> fractions;

  @override
  Future<HardnestedResult> recoverKey({
    required int cuid,
    required List<int> ntEnc,
    required List<int> parEnc,
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) async {
    fractions.forEach(onProgress ?? (_) {});
    return (key: null, outcome: HardnestedOutcome.noKey);
  }
}

/// Answers every weak-nested nonce with [keys], so a test can get a key into the
/// run before the step it means to interrupt.
///
/// [onFirstCall] fires once, as the first nonce is attacked, for a test that
/// wants to stop the run from inside the sweep and then read [calls] to see how
/// many more the sweep went on to attack.
class FakeNested implements NestedRecoverer {
  FakeNested(BigInt key, {this.onFirstCall}) : keys = [key];

  /// For samples that fit several keys.
  FakeNested.several(this.keys, {this.onFirstCall});

  final List<BigInt> keys;
  final void Function()? onFirstCall;
  int calls = 0;

  @override
  Future<List<BigInt>> recoverKeys(NestedNonce nonce) async {
    if (++calls == 1) onFirstCall?.call();
    return keys;
  }
}

/// Calls [onStarted] as the attack begins, then reports `stopped` if that left
/// the run cancelled and `noKey` if it did not - so a test can stop the run from
/// inside the step that is running.
class FakeInterruptingHardnested implements HardnestedRecoverer {
  FakeInterruptingHardnested({required this.onStarted});

  final void Function() onStarted;
  int calls = 0;

  /// What `isCancelled` answered when the attack asked, which is the only way
  /// to see that callback bound to the right flag: a fake that reported
  /// `stopped` regardless would pass identically with it bound to `_disposed`.
  bool? sawCancelled;

  @override
  Future<HardnestedResult> recoverKey({
    required int cuid,
    required List<int> ntEnc,
    required List<int> parEnc,
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) async {
    calls++;
    onProgress?.call(0.47);
    onStarted();
    // Polled after, not before: the callback above is what asks the run to end,
    // and a real engine would see it at its next bucket.
    sawCancelled = isCancelled?.call() ?? false;
    return (
      key: null,
      outcome: sawCancelled!
          ? HardnestedOutcome.stopped
          : HardnestedOutcome.noKey,
    );
  }
}

/// The reader-sweep counterpart of [FakeNested]'s `onFirstCall`.
class FakeStoppingMfKey32 implements MfKey32Recoverer {
  FakeStoppingMfKey32({required this.key, required this.onFirstCall});

  final BigInt key;
  final void Function() onFirstCall;
  int calls = 0;

  @override
  Future<PairResult> pairKey(
    int uid,
    ReaderAttempt attempt,
    List<ReaderAttempt> partners,
  ) async {
    if (++calls == 1) onFirstCall();
    return (key: key, ambiguous: false);
  }
}

/// Parks inside the attack until [release] completes, so a test can act on the
/// controller while a run is genuinely in flight and nothing else is emitting.
///
/// The two things that need it both turn on *when* something happens rather
/// than what: that `stop()` notifies by itself (any later emission would mask a
/// missing notify) and that `stop()` is inert on a disposed controller (which
/// needs `_running` still true, or the guard under test is never reached).
class FakeParkedHardnested implements HardnestedRecoverer {
  final release = Completer<void>();
  final parked = Completer<void>();

  @override
  Future<HardnestedResult> recoverKey({
    required int cuid,
    required List<int> ntEnc,
    required List<int> parEnc,
    void Function(double fraction)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (!parked.isCompleted) parked.complete();
    await release.future;
    return (key: null, outcome: HardnestedOutcome.stopped);
  }
}

/// A dictionary of [entries] candidates for one sector key.
StaticCandidateDict dictOf(int cuid, int entries) {
  final builder = CuidDictBuilder()
    ..add(
      sector: 3,
      isKeyA: true,
      keys: Uint64List.fromList(List.generate(entries, (i) => i + 1)),
    );
  return StaticCandidateDict.built(cuid, builder.build());
}

/// What Stop does, and the one thing it must not do.
///
/// Before it existed, the engine's cancellation was reachable only by popping
/// the page - which runs dispose() and abandons every key the run had already
/// recovered. So the whole of Stop is the difference between the two: both end
/// the run early, and exactly one of them keeps the keys. A `_cancelled` that
/// drifted into being another name for `_disposed` would pass every test about
/// stopping and silently undo the reason for it.
void _stopGroup() {
  group('Stop', () {
    // One weak pair (recovered before the hardnested step) and two hardnested
    // groups, so there is both something to save and a step left to skip.
    const log =
        'Sec 1 key A cuid e37aa759 nt0 aaaaaaaa ks0 11111111 par0 1111 '
        'nt1 bbbbbbbb ks1 22222222 par1 1111 dist 0\n'
        'Sec 5 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111\n'
        'Sec 6 key A cuid e37aa759 nt0 aabbccdd ks0 11223344 par0 1111\n';
    final recovered = BigInt.parse('A0A1A2A3A4A5', radix: 16);

    // The wiring both helpers below share. Only the hardnested fake differs.
    RecoverController controllerWith(
      HardnestedRecoverer hard,
      FakeUploadClient client,
    ) => RecoverController(
      client: client,
      nestedRecoverer: FakeNested(recovered),
      hardnestedRecoverer: hard,
      knownKeyFilter: (_) => FakeKnownKeys(),
    );

    ({
      RecoverController controller,
      FakeUploadClient client,
      FakeInterruptingHardnested hard,
    })
    build({required void Function(RecoverController) onAttackStarted}) {
      final client = FakeUploadClient(log);
      late final RecoverController controller;
      final hard = FakeInterruptingHardnested(
        onStarted: () => onAttackStarted(controller),
      );
      controller = controllerWith(hard, client);
      return (controller: controller, client: client, hard: hard);
    }

    test('ends the run early but still writes what it found', () async {
      final parts = build(onAttackStarted: (c) => c.stop());
      addTearDown(parts.controller.dispose);

      await parts.controller.start();

      expect(
        parts.hard.calls,
        1,
        reason: 'the second hardnested group must not be started',
      );
      expect(
        parts.controller.state,
        isA<RecoverSaved>(),
        reason: 'a stopped run still reports, rather than looking like a hang',
      );
      expect(
        (parts.controller.state as RecoverSaved).keys,
        contains('A0A1A2A3A4A5'),
        reason: 'the key found before Stop is the thing being kept',
      );
      expect(
        parts.client.framesSent,
        greaterThan(0),
        reason: 'and it reached the card',
      );
      expect(
        (parts.controller.state as RecoverSaved).stopped,
        isTrue,
        reason: 'and the summary says so, or it reads as a complete run',
      );
    });

    // The other half of the contract. Same run, same moment, but the page goes
    // instead - and then the dictionary write must not happen at all, because
    // it is a read-modify-write over a client the page no longer owns.
    test('backing out of the page writes nothing', () async {
      final parts = build(onAttackStarted: (c) => c.dispose());

      await parts.controller.start();

      expect(parts.hard.calls, 1);
      // The precondition, asserted because without it this test's only claim is
      // a negative one and it stops testing anything. A mutation that stopped
      // registering keys at all makes `added` empty, upload() short-circuits
      // before any write, and framesSent is 0 for a reason with nothing to do
      // with dispose() - which it did, and this test passed.
      expect(
        parts.controller.entries.any((e) => e.key == 'A0A1A2A3A4A5'),
        isTrue,
        reason: 'a key has to have been pending when the page went',
      );
      expect(
        parts.client.framesSent,
        0,
        reason: 'a disposed run must not touch the shared client',
      );
    });

    test('stop() before a run has started does nothing', () {
      final parts = build(onAttackStarted: (_) {});
      addTearDown(parts.controller.dispose);

      parts.controller.stop();

      expect(parts.controller.cancelled, isFalse);
    });

    /// Starts a run and returns once it is parked inside the attack, so the
    /// test can act with nothing else emitting.
    ({
      RecoverController controller,
      FakeParkedHardnested hard,
      Future<void> run,
    })
    parked() {
      final hard = FakeParkedHardnested();
      final controller = controllerWith(hard, FakeUploadClient(log));
      return (controller: controller, hard: hard, run: controller.start());
    }

    // Reachable because the confirmation dialog is awaited: the page can be
    // popped while it is open, and the handler then calls stop() on a disposed
    // controller that is still running. notifyListeners() asserts in that
    // state, so without the guard this is a debug-build crash out of an async
    // button callback - which lands in the log as [uncaught] with nothing
    // naming the operation.
    test('stop() after the page has gone does nothing', () async {
      final p = parked();
      await p.hard.parked.future;
      expect(p.controller.running, isTrue, reason: 'the guard needs this true');

      p.controller.dispose();

      expect(p.controller.stop, returnsNormally);
      expect(p.controller.cancelled, isFalse);
      p.hard.release.complete();
      await p.run;
    });

    // The flag exists to be shown, and nothing else shows it: an attack notices
    // a Stop only at its next bounded check, and a hardnested bucket can be a
    // long way off. Without this notify the button stays enabled through the
    // whole of the wait it was pressed to end.
    //
    // Asserted while the run is parked, because any later emission would carry
    // the flag to the page anyway and mask a missing notify - which it did.
    test('stop() tells the page by itself', () async {
      final p = parked();
      addTearDown(p.controller.dispose);
      await p.hard.parked.future;
      var fires = 0;
      p.controller.addListener(() => fires++);

      p.controller.stop();

      expect(fires, 1, reason: 'stop() has to notify on its own');
      expect(p.controller.cancelled, isTrue);
      p.hard.release.complete();
      await p.run;
    });

    // The readout must not keep showing the figure of the attack that Stop
    // ended. Asserted on sequence position rather than a count: _emit fires on
    // every call and _tick emits the same value, so any count is fragile.
    test('the stopped attack leaves no figure on screen', () async {
      final seen = <RecoverState>[];
      final parts = build(onAttackStarted: (c) => c.stop());
      addTearDown(parts.controller.dispose);
      parts.controller.addListener(() => seen.add(parts.controller.state));

      await parts.controller.start();

      expect(
        seen.whereType<RecoverCalculating>().any((s) => s.fraction == 0.47),
        isTrue,
        reason: 'the fixture has to have put a figure up to begin with',
      );
      final uploadAt = seen.indexWhere((s) => s is RecoverUploading);
      expect(uploadAt, greaterThan(0), reason: 'the save has to be reached');
      final lastPhase = seen
          .take(uploadAt)
          .whereType<RecoverCalculating>()
          .last;
      expect(lastPhase.fraction, isNull);
      expect(lastPhase.label, isNull);
    });

    // The sector the user watched for however long before pressing Stop. It
    // used to be dropped, which reads as though it was never attempted.
    test('the stopped sector is still reported', () async {
      final parts = build(onAttackStarted: (c) => c.stop());
      addTearDown(parts.controller.dispose);

      await parts.controller.start();

      expect(
        parts.hard.sawCancelled,
        isTrue,
        reason: 'the attack has to see the Stop through its own isCancelled',
      );
      final row = parts.controller.entries.firstWhere(
        (e) => e.kind == RecoverKind.hardnested,
      );
      expect(row.sectorName, '5');
      expect(row.key, isNull);
      expect(row.note, isNotNull);
      // A row, but not a finished unit: the attack was abandoned, so counting
      // it would have the readout claim progress the run did not make. One
      // unit done here is the weak pair recovered before the Stop; the second
      // hardnested group was never started.
      expect(parts.controller.doneUnits, 1);
      expect(parts.controller.totalUnits, 3);
    });

    // Every attack has its own Stop check, and until these existed only the
    // hardnested one was pinned - each of the others could be reverted to
    // `_disposed` with the whole suite still green. They matter because of this
    // controller's own premise: the nonce logs are never cleared, so a mature
    // run re-attacks every nonce ever collected. A reader sweep is the longest
    // serial stretch of such a run.
    test('a Stop during the reader sweep ends it', () async {
      const readerLog =
          'Sec 1 key A cuid 11111111 nt0 11111111 nr0 11111111 ar0 11111111 '
          'nt1 22222222 nr1 22222222 ar1 22222222\n'
          'Sec 2 key A cuid 11111111 nt0 33333333 nr0 33333333 ar0 33333333 '
          'nt1 44444444 nr1 44444444 ar1 44444444\n'
          'Sec 3 key A cuid 11111111 nt0 55555555 nr0 55555555 ar0 55555555 '
          'nt1 66666666 nr1 66666666 ar1 66666666\n';
      final client = FakeUploadClient('', byPath: {pathNonceLog: readerLog});
      late final RecoverController controller;
      final reader = FakeStoppingMfKey32(
        key: recovered,
        onFirstCall: () => controller.stop(),
      );
      controller = RecoverController(
        client: client,
        mfRecoverer: reader,
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(
        reader.calls,
        1,
        reason: 'the sweep must not run on through the remaining nonces',
      );
      expect(controller.state, isA<RecoverSaved>());
      expect(
        (controller.state as RecoverSaved).keys,
        contains('A0A1A2A3A4A5'),
        reason: 'the key recovered before the Stop is still kept',
      );
    });

    // The weak path is batched four at a time, so its guard is at the batch
    // boundary - asserting exactly four pins that, rather than just "fewer
    // than all of them".
    test('a Stop during the weak sweep ends it at the batch boundary', () async {
      final pairs = [
        for (var sector = 1; sector <= 8; sector++)
          'Sec $sector key A cuid e37aa759 nt0 aaaaaaaa ks0 11111111 par0 1111 '
              'nt1 bbbbbbbb ks1 22222222 par1 1111 dist 0',
      ].join('\n');
      late final RecoverController controller;
      final nested = FakeNested(
        recovered,
        onFirstCall: () => controller.stop(),
      );
      controller = RecoverController(
        client: FakeUploadClient('$pairs\n'),
        nestedRecoverer: nested,
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(
        nested.calls,
        4,
        reason: 'the batch in flight finishes; the next one must not start',
      );
    });

    // The step a user is most likely to interrupt: the write's own comment
    // calls it minutes over BLE, and it is the one with a percentage on screen.
    // A cancelled upload used to return without a row, so the card the user had
    // watched vanished from the summary - and with _wroteCandidates left false,
    // so did the "verify these on the device" footnote.
    test(
      'a Stop during the candidate upload says which card lost out',
      () async {
        const staticLog =
            'Sec 3 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111 '
            'dist 0\n';
        late final RecoverController controller;
        final client = FakeUploadClient(staticLog)
          ..frameDelay = const Duration(milliseconds: 1);
        client.onFrameSent = (frames) {
          if (frames == 1) controller.stop();
        };
        controller = RecoverController(
          client: client,
          staticRecoverer: FakeStaticRecoverer([dictOf(0xe37aa759, 4000)]),
          knownKeyFilter: (_) => FakeKnownKeys(),
        );
        addTearDown(controller.dispose);

        await controller.start();

        expect(controller.state, isA<RecoverSaved>());
        final row = controller.entries.firstWhere(
          (e) => e.kind == RecoverKind.staticEncrypted,
        );
        expect(
          row.note,
          isNotNull,
          reason: 'the interrupted card has to be named, not dropped',
        );
        expect(
          row.candidateCount,
          isNull,
          reason: 'the file it would point at was deleted on the way out',
        );
      },
    );

    // The loop's own guard, which the test above cannot reach: there the
    // cancelled write throws and the catch returns before the next iteration
    // ever starts.
    //
    // Reaching it needs a card that finishes *without* a write, so the loop
    // actually comes round again - a dictionary whose generation failed does
    // that. The Stop then lands on the second card's guard, and that card must
    // not be uploaded at all: a row saying "stopped before the candidates were
    // saved" would claim it was attempted.
    test('a Stop between cards does not start the next one', () async {
      const twoStatic =
          'Sec 3 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111 '
          'dist 0\n'
          'Sec 4 key A cuid 11223344 nt0 aabbccdd ks0 11223344 par0 1111 '
          'dist 0\n';
      final client = FakeUploadClient(twoStatic);
      final controller = RecoverController(
        client: client,
        staticRecoverer: FakeStaticRecoverer([
          StaticCandidateDict.failed(0xe37aa759, StateError('no candidates')),
          dictOf(0x11223344, 20),
        ]),
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);
      // _tick runs at the top of each iteration, so doneUnits reaching 1 is the
      // first card starting. That card writes nothing, so the Stop asked for
      // here is still unspent when the loop comes round to the second.
      controller.addListener(() {
        if (controller.doneUnits == 1) controller.stop();
      });

      await controller.start();

      expect(
        client.framesSent,
        0,
        reason: 'the second dictionary must never be sent',
      );
      expect(
        controller.entries
            .where((e) => e.kind == RecoverKind.staticEncrypted)
            .length,
        1,
        reason: 'and it gets no row, because it was not attempted',
      );
    });

    // The whole static-encrypted batch is skipped by a guard of its own, which
    // runs after the hardnested groups. Without a fixture carrying both kinds
    // it was unreachable: a Stop during hardnested would still fall through and
    // generate every candidate dictionary - minutes of work the user had just
    // asked to end, and a device write after it.
    test('a Stop during hardnested skips the static batch', () async {
      const mixed =
          'Sec 5 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111\n'
          'Sec 3 key A cuid 11223344 nt0 aabbccdd ks0 11223344 par0 1111 '
          'dist 0\n';
      late final RecoverController controller;
      final staticRecoverer = FakeStaticRecoverer([dictOf(0x11223344, 20)]);
      final hard = FakeInterruptingHardnested(
        onStarted: () => controller.stop(),
      );
      final client = FakeUploadClient(mixed);
      controller = RecoverController(
        client: client,
        hardnestedRecoverer: hard,
        staticRecoverer: staticRecoverer,
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(hard.calls, 1, reason: 'the fixture has to reach hardnested');
      expect(
        staticRecoverer.askedAbout,
        0,
        reason: 'candidate generation must not be entered at all',
      );
      expect(
        client.framesSent,
        0,
        reason: 'and nothing is written to the card',
      );
    });

    // Stop is offered while there is something to stop, and withdrawn for the
    // one step it must not interrupt. `_running` stays true through the
    // dictionary write, and retrySave sets it for an operation that is nothing
    // but that write - so a button gated on `running` alone would sit over the
    // save and do nothing when pressed, which is the failure offering a Stop
    // is meant to avoid.
    test(
      'Stop is offered during an attack, and not once the run has ended',
      () async {
        final p = parked();
        addTearDown(p.controller.dispose);
        await p.hard.parked.future;

        expect(
          p.controller.canStop,
          isTrue,
          reason: 'an attack in flight is exactly what Stop is for',
        );

        p.hard.release.complete();
        await p.run;

        expect(
          p.controller.canStop,
          isFalse,
          reason: 'and nothing is left to stop once the run has ended',
        );
      },
    );

    test('Stop is not offered while the dictionary is being written', () async {
      // One weak pair and nothing else: the only device write this run makes is
      // the user dictionary at the end, so a frame hook can only fire inside
      // the save. With a static card in the fixture it would also fire during a
      // candidate upload, where Stop *should* still be on offer.
      const weakOnly =
          'Sec 1 key A cuid e37aa759 nt0 aaaaaaaa ks0 11111111 par0 1111 '
          'nt1 bbbbbbbb ks1 22222222 par1 1111 dist 0';
      bool? duringSave;
      final client = FakeUploadClient(weakOnly);
      final controller = RecoverController(
        client: client,
        nestedRecoverer: FakeNested(recovered),
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);
      client.onFrameSent = (_) => duringSave ??= controller.canStop;

      await controller.start();

      expect(
        client.framesSent,
        greaterThan(0),
        reason: 'the fixture has to actually reach a write',
      );
      expect(duringSave, isFalse);

      // The latch has to be released, and this is where that shows: _saving is
      // an instance field, so one left true would withdraw Stop for the rest of
      // the page's life - every later run offering a button that never appears.
      final offered = <bool>[];
      controller.addListener(() => offered.add(controller.canStop));

      await controller.start();

      expect(
        offered,
        contains(true),
        reason: 'a second run has to offer Stop again',
      );
    });

    // Stop during the log download, which until flipperlib #13 could not be
    // honoured at all - storageReadChunked took no isCancelled, so the button
    // was hidden for the whole of it rather than offered and ignored.
    //
    // What is pinned here: that the button is offered, and that the read's
    // cancellation is reported as a stopped run rather than as a storage
    // error. That `isCancelled` is passed through is held by 'the rest of the
    // log does not bring the download back' alone, which without it waits for
    // ever: the other fakes hand over the whole file at once. What the
    // pass-through does is pinned in flipperlib, by storage_read_cancel_test.
    group('during the download', () {
      // Cancels the read the way the real one now does: throws at the frame
      // where the caller asked, leaving the request itself in flight.
      ({RecoverController controller, FakeUploadClient client}) build() {
        final client = FakeUploadClient(log);
        late final RecoverController controller;
        controller = RecoverController(
          client: client,
          nestedRecoverer: FakeNested(recovered),
          hardnestedRecoverer: FakeHardnested([0.1]),
          knownKeyFilter: (_) => FakeKnownKeys(),
        );
        client.onReadFrame = () {
          if (controller.state is RecoverDownloading) controller.stop();
        };
        return (controller: controller, client: client);
      }

      test('Stop is offered while the logs are downloading', () async {
        bool? offered;
        final parts = build();
        addTearDown(parts.controller.dispose);
        parts.controller.addListener(() {
          if (parts.controller.state is RecoverDownloading) {
            offered ??= parts.controller.canStop;
          }
        });

        await parts.controller.start();

        expect(
          offered,
          isTrue,
          reason: 'the read honours it now, so the button belongs there',
        );
      });

      // The read's cancellation is ours, not a fault. Reporting it as a storage
      // error would tell the user their card or cable failed when they pressed
      // the button themselves.
      test('a cancelled read is not reported as a read error', () async {
        final parts = build();
        addTearDown(parts.controller.dispose);

        await parts.controller.start();

        expect(parts.controller.state, isA<RecoverSaved>());
        final saved = parts.controller.state as RecoverSaved;
        expect(saved.stopped, isTrue);
        expect(saved.keys, isEmpty, reason: 'nothing had been attacked yet');
        expect(
          parts.client.framesSent,
          0,
          reason: 'and nothing is written to the card',
        );
      });

      // The firmware has no way to break off a read, so what is left of the
      // window comes in after the run has ended, and flipperlib goes on
      // reporting how far it is.
      test('the rest of the log does not bring the download back', () async {
        final client = FakeDrainingClient(log);
        final controller = RecoverController(client: client);
        addTearDown(controller.dispose);
        client.onReadFrame = controller.stop;

        await controller.start();
        expect(controller.state, isA<RecoverSaved>());
        client.rest.complete();
        await client.drained.future;

        expect(controller.state, isA<RecoverSaved>());
      });

      test('no attack is started after it', () async {
        final parts = build();
        addTearDown(parts.controller.dispose);

        await parts.controller.start();

        expect(parts.controller.entries, isEmpty);
        expect(
          parts.controller.totalUnits,
          0,
          reason: 'the run never got as far as planning the work',
        );
      });
    });

    // The flag is per-run. A Stop left set would end the next run before it
    // reached its first attack, with nothing on screen saying why.
    test('a new run is not already cancelled', () async {
      final parts = build(onAttackStarted: (c) => c.stop());
      addTearDown(parts.controller.dispose);

      await parts.controller.start();
      expect(parts.controller.cancelled, isTrue);

      await parts.controller.start();
      expect(
        parts.hard.calls,
        greaterThan(1),
        reason: 'the second run has to actually attack',
      );
    });
  });
}

/// What the app's own update is told is running, which it asks about first
/// because closing the app ends a recovery with it (#549).
///
/// Read while the run is parked or from inside the write, because a count read
/// only once it has ended is empty with the counting gone too.
void _activityGroup() {
  group('a recovery, to the app update that would stop it', () {
    test('a run counts as key recovery while it runs', () async {
      final client = FakeUploadClient(
        'Sec 5 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111\n',
      );
      final hard = FakeParkedHardnested();
      final controller = RecoverController(
        client: client,
        hardnestedRecoverer: hard,
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);

      final run = controller.start();
      await hard.parked.future;

      expect(client.activity.running, [FlipperWork.keyRecovery]);

      hard.release.complete();
      await run;

      expect(client.activity.running, isEmpty);
    });

    group('a retried save', () {
      const log =
          'Sec 3 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111 '
          'dist 0\n';

      /// A run whose dictionary write was refused, so there is a save to
      /// retry - the setup 'writes again without redoing the run' uses.
      Future<({RecoverController controller, FakeUploadClient client})>
      failedSave() async {
        final client = FakeUploadClient(log)
          ..refuseWrite = (p) => p == mfClassicKeyDict.user;
        final controller = RecoverController(
          client: client,
          staticRecoverer: FakeStaticRecoverer([dictOf(0xe37aa759, 50)]),
          knownKeyFilter: (_) =>
              FakeKnownKeys(nested: BigInt.parse('A0A1A2A3A4A5', radix: 16)),
        );
        addTearDown(controller.dispose);
        await controller.start();
        expect(
          controller.state,
          isA<RecoverError>(),
          reason: 'the fixture has to leave a save to retry',
        );
        return (controller: controller, client: client);
      }

      test('counts as key recovery while it writes', () async {
        final failed = await failedSave();
        final client = failed.client;
        final during = <List<FlipperWork>>[];
        client
          ..refuseWrite = null
          ..onFrameSent = (_) => during.add(client.activity.running);

        await failed.controller.retrySave();

        expect(failed.controller.state, isA<RecoverSaved>());
        expect(during, isNotEmpty, reason: 'the retry has to reach the card');
        expect(during, everyElement([FlipperWork.keyRecovery]));
        expect(client.activity.running, isEmpty);
      });

      test('stops counting once a refused one has ended', () async {
        final failed = await failedSave();
        final client = failed.client;
        final during = <List<FlipperWork>>[];
        // Asked of every frame the write sends, so it doubles as the moment
        // to read what is running - before it refuses the one that matters.
        client.refuseWrite = (p) {
          during.add(client.activity.running);
          return p == mfClassicKeyDict.user;
        };

        await failed.controller.retrySave();

        expect(failed.controller.state, isA<RecoverError>());
        expect(during, isNotEmpty);
        expect(during, everyElement([FlipperWork.keyRecovery]));
        expect(client.activity.running, isEmpty);
      });
    });
  });
}

/// The readout's own arithmetic. Nothing asserted this, and two bugs lived
/// through it during development: units planned per card but ticked once for
/// the batch, and keys found in the dictionary ticking a counter sized without
/// them. Both leave the bar permanently short of its own total.
void _unitAccountingGroup() {
  group('the progress counter adds up', () {
    const twoCards =
        'Sec 3 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111 dist 0\n'
        'Sec 3 key B cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111 dist 0\n'
        'Sec 4 key A cuid 11223344 nt0 aabbccdd ks0 11223344 par0 1111 dist 0\n';

    test('every planned unit is finished by the end of a run', () async {
      final upload = FakeUploadClient(twoCards);
      final controller = RecoverController(
        client: upload,
        staticRecoverer: FakeStaticRecoverer([
          dictOf(0xe37aa759, 50),
          dictOf(0x11223344, 50),
        ]),
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(controller.totalUnits, 2, reason: 'two cards, two units');
      expect(controller.doneUnits, controller.totalUnits);
    });

    // Nested samples that fit more than one key: every one is a row and goes to
    // the dictionary, since the Flipper can try them on the card and this
    // cannot tell which is real. One sector key, so one unit.
    test('every key a nested nonce fits is kept, as one unit', () async {
      const weak =
          'Sec 1 key A cuid e37aa759 nt0 aaaaaaaa ks0 11111111 par0 1111 '
          'nt1 bbbbbbbb ks1 22222222 par1 1111 dist 0';
      final keys = [
        BigInt.parse('A0A1A2A3A4A5', radix: 16),
        BigInt.parse('B0B1B2B3B4B5', radix: 16),
      ];
      final controller = RecoverController(
        client: FakeUploadClient(weak),
        nestedRecoverer: FakeNested.several(keys),
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(
        [for (final entry in controller.entries) entry.key],
        ['A0A1A2A3A4A5', 'B0B1B2B3B4B5'],
      );
      expect(
        (controller.state as RecoverSaved).keys,
        containsAll(['A0A1A2A3A4A5', 'B0B1B2B3B4B5']),
      );
      expect(controller.totalUnits, 1);
      expect(controller.doneUnits, 1);
    });

    // No key is an answer, not a failure: the sector key keeps its row, with
    // nothing on it, and its unit.
    test(
      'a nested nonce that fits no key keeps its row and its unit',
      () async {
        const weak =
            'Sec 1 key A cuid e37aa759 nt0 aaaaaaaa ks0 11111111 par0 1111 '
            'nt1 bbbbbbbb ks1 22222222 par1 1111 dist 0';
        final controller = RecoverController(
          client: FakeUploadClient(weak),
          nestedRecoverer: FakeNested.several(const []),
          knownKeyFilter: (_) => FakeKnownKeys(),
        );
        addTearDown(controller.dispose);

        await controller.start();

        expect(controller.entries.map((e) => (e.sectorName, e.key, e.note)), [
          ('1', null, null),
        ]);
        expect(controller.totalUnits, 1);
        expect(controller.doneUnits, 1);
      },
    );

    // A build before #832 saved one of the keys that fit, often not the real
    // one. A key in the dictionary must not stop the attack, or the real key
    // is never found.
    test(
      'a nested nonce is attacked even when a key that fits is known',
      () async {
        const weak =
            'Sec 1 key A cuid e37aa759 nt0 aaaaaaaa ks0 11111111 par0 1111 '
            'nt1 bbbbbbbb ks1 22222222 par1 1111 dist 0';
        final wrong = BigInt.parse('B0B1B2B3B4B5', radix: 16);
        final real = BigInt.parse('A0A1A2A3A4A5', radix: 16);
        final nested = FakeNested.several([wrong, real]);
        final controller = RecoverController(
          client: FakeUploadClient(weak),
          nestedRecoverer: nested,
          knownKeyFilter: (_) => FakeKnownKeys(nested: wrong),
        );
        addTearDown(controller.dispose);

        await controller.start();

        expect(nested.calls, 1);
        expect(
          (controller.state as RecoverSaved).keys,
          contains('A0A1A2A3A4A5'),
        );
        expect((controller.state as RecoverSaved).skippedKnown, 0);
      },
    );

    // A key answered by the dictionary was removed from the plan, so it must
    // not advance the counter either.
    test('a key skipped as known does not advance the counter', () async {
      final upload = FakeUploadClient(twoCards);
      final controller = RecoverController(
        client: upload,
        staticRecoverer: FakeStaticRecoverer([dictOf(0xe37aa759, 50)]),
        knownKeyFilter: (_) =>
            FakeKnownKeys(nested: BigInt.parse('A0A1A2A3A4A5', radix: 16)),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(controller.doneUnits, controller.totalUnits);
    });

    // The bug the collapsed model exists for: a hardnested group that ended at
    // 47% used to sit there through the next group's table decompression,
    // which reports nothing at all.
    test('a fraction does not survive the group that produced it', () async {
      // Two hardnested groups: single-sample lines with no `dist`, which is
      // what separates them from static-encrypted.
      const hardLog =
          'Sec 5 key A cuid e37aa759 nt0 db7df8ae ks0 77ff617e par0 1111\n'
          'Sec 6 key A cuid e37aa759 nt0 aabbccdd ks0 11223344 par0 1111\n';
      final seen = <RecoverCalculating>[];
      final controller = RecoverController(
        client: FakeUploadClient(hardLog),
        hardnestedRecoverer: FakeHardnested([0.47]),
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);
      controller.addListener(() {
        final state = controller.state;
        if (state is RecoverCalculating) seen.add(state);
      });

      await controller.start();

      expect(
        seen.any((s) => s.fraction == 0.47),
        isTrue,
        reason: 'the attack has to report while it runs',
      );
      expect(
        seen.last.fraction,
        isNull,
        reason: 'and the figure must not outlive the group it measured',
      );
    });

    // A phase that can name itself must also stop naming itself. A state per
    // phase used to leave its own last reading up after the phase ended - a
    // hardnested group that finished at 47% sat there through the next group's
    // table decompression, which reports nothing.
    test('a label does not outlive the phase it describes', () async {
      final upload = FakeUploadClient(twoCards);
      final seen = <RecoverCalculating>[];
      final controller = RecoverController(
        client: upload,
        staticRecoverer: FakeStaticRecoverer([
          dictOf(0xe37aa759, 50),
          dictOf(0x11223344, 50),
        ]),
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);
      controller.addListener(() {
        final state = controller.state;
        if (state is RecoverCalculating) seen.add(state);
      });

      await controller.start();

      expect(
        seen.any((s) => s.label != null),
        isTrue,
        reason: 'generation has to say what it is doing',
      );
      expect(
        seen.last.label,
        isNull,
        reason: 'and stop saying it once the work it named is done',
      );
    });

    // Every planned unit has to be accounted for even when the whole batch
    // failed, or the readout ends a run short of its own total.
    test('a failed generation still finishes its cards', () async {
      final upload = FakeUploadClient(twoCards);
      final controller = RecoverController(
        client: upload,
        staticRecoverer: FakeStaticRecoverer(
          const [],
          throws: StateError('engine gone'),
        ),
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);

      await controller.start();

      expect(controller.totalUnits, 2, reason: 'two cards were planned');
      expect(controller.doneUnits, controller.totalUnits);
    });

    // The generation step is the one that used to leave a finished hardnested
    // percentage on screen for minutes.
    test('candidate generation names itself', () async {
      final upload = FakeUploadClient(twoCards);
      final seen = <RecoverState>[];
      final controller = RecoverController(
        client: upload,
        staticRecoverer: FakeStaticRecoverer([
          dictOf(0xe37aa759, 50),
          dictOf(0x11223344, 50),
        ]),
        knownKeyFilter: (_) => FakeKnownKeys(),
      );
      addTearDown(controller.dispose);
      controller.addListener(() => seen.add(controller.state));

      await controller.start();

      expect(
        seen.whereType<RecoverCalculating>().any((s) => s.label != null),
        isTrue,
        reason: 'generation has to say what it is doing, not just "recovering"',
      );
    });
  });
}
