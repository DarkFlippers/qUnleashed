// The Ultralight-C recovery run, driven directly.
//
// The card these challenges came from is already erased - that is what the
// firmware did to collect them - so the orderings here are not tidiness. The
// restore file is what lets the key go back, and it has to be on the device
// before anything else is reported as done; the challenge file must never be
// deleted by this app, because the firmware deletes it only after proving the
// key on the card; and a stopped run has to hand its finished sweeps to the
// next one, because each of them is minutes.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/ulc/ulc_controller.dart';
import 'package:qunleashed/pages/tools/ulc/ulc_files.dart';
import 'package:qunleashed/pages/tools/ulc/ulc_recoverer.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:qunleashed/services/progress_throttle.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';

import 'ulc_fakes.dart';

/// A controller over [client], with the fixture card already on the device
/// unless [empty].
({UlcController controller, UlcFakeClient client, FakeUlcRecoverer engine})
_build({
  UlcFakeClient? client,
  FakeUlcRecoverer? engine,
  bool empty = false,
  String? file,
  // The one test that disposes the controller itself has to say so: a
  // ChangeNotifier disposed twice throws, and the teardown would be the second.
  bool autoDispose = true,
}) {
  final fake = client ?? UlcFakeClient();
  if (!empty) fake.files[ulcFixturePath] = file ?? ulcFixtureFile;
  final recoverer = engine ?? FakeUlcRecoverer();
  final controller = UlcController(client: fake, recoverer: recoverer);
  addTearDown(() {
    if (autoDispose) controller.dispose();
    fake.disposeLink();
  });
  return (controller: controller, client: fake, engine: recoverer);
}

Future<UlcController> _opened({
  UlcFakeClient? client,
  FakeUlcRecoverer? engine,
  String? file,
}) async {
  final built = _build(client: client, engine: engine, file: file);
  await built.controller.refresh();
  await built.controller.open(built.controller.files.single);
  return built.controller;
}

/// A controller over a gated engine, so a test can act while a search runs.
///
/// Separate from [_opened] because that one is typed to [FakeUlcRecoverer],
/// whose whole run is over before `crack()` returns.
Future<({UlcController controller, UlcFakeClient client})> _openedGated(
  GatedUlcRecoverer engine, {
  UlcFakeClient? client,
}) async {
  final fake = client ?? UlcFakeClient();
  fake.files[ulcFixturePath] = ulcFixtureFile;
  final controller = UlcController(
    client: fake,
    recoverer: engine,
    // No floor: these tests drive a search faster than real time, and the
    // default 150 ms one would drop every report they make - which looks
    // exactly like the regression they exist to catch.
    throttle: ProgressThrottle(minInterval: Duration.zero),
  );
  addTearDown(() {
    controller.dispose();
    fake.disposeLink();
  });
  await controller.refresh();
  await controller.open(controller.files.single);
  return (controller: controller, client: fake);
}

void main() {
  group('listing the erased cards', () {
    test('finds the challenge files and nothing else', () async {
      final built = _build();
      built.client.files['$ulcRecoveryDir/notes.txt'] = 'hello';

      await built.controller.refresh();

      expect(built.controller.files.map((f) => f.name), [ulcFixtureName]);
      expect(built.controller.error, isNull);
    });

    test('an absent folder is not a failure', () async {
      // A device that has never run the recovery has no such folder, and the
      // firmware says so by name rather than by an error string.
      final built = _build(empty: true);

      await built.controller.refresh();

      expect(built.controller.files, isEmpty);
      expect(built.controller.error, isNull);
    });

    test('a folder that will not list is', () async {
      final built = _build();
      built.client.listThrows[ulcRecoveryDir] = StateError('no SD card');

      await built.controller.refresh();

      expect(built.controller.error, UlcFailure.listFailed);
    });

    test('says which cards already have a key waiting', () async {
      // That card needs a tap on the Flipper, not another crack: cracking it
      // again is minutes spent to produce a file that is already there.
      final built = _build();
      built.client.files['$ulcRestoreDir/$ulcFixtureName'] = 'anything';

      await built.controller.refresh();

      expect(built.controller.files.single.restoreWaiting, isTrue);
    });

    test(
      'a restore folder that will not list costs a flag, not the run',
      () async {
        // Best-effort: the row simply does not say a key is waiting, and
        // cracking again produces the same key.
        final built = _build();
        built.client.listThrows[ulcRestoreDir] = StateError('busy');

        await built.controller.refresh();

        expect(built.controller.error, isNull);
        expect(built.controller.files.single.restoreWaiting, isFalse);
      },
    );
  });

  group('opening a card', () {
    test('reads the challenges and names the generator', () async {
      final controller = await _opened();

      expect(controller.challenges!.uidHex, ulcFixtureUidHex);
      expect(controller.challenges!.chip, UlcChip.uscuidV1);
      expect(controller.lfsr, UlcLfsr.mifareClassic);
      expect(controller.error, isNull);
    });

    test(
      'a card with no known generator is said so before anything is spent',
      () async {
        // One DES block against four 2^28 sweeps. And the page must not read it
        // as "this card is genuine" - a chip nobody has catalogued answers the
        // same way.
        final controller = await _opened(
          engine: FakeUlcRecoverer(lfsr: UlcLfsr.none),
        );

        expect(controller.error, UlcFailure.noGenerator);
        expect(controller.challenges, isNotNull);
      },
    );

    test('a half-collected card is reported with what it has', () async {
      // Not damage: the firmware will resume the collection, so the user has to
      // finish it on the device. The parsed file comes back anyway so the page
      // can name the card and say how far it got.
      final controller = await _opened(file: ulcPartialFile());

      expect(controller.error, UlcFailure.collectionUnfinished);
      expect(controller.challenges!.wipedPages, 2);
      expect(controller.challenges!.isComplete, isFalse);
    });

    test('a damaged file says which way, and holds no challenges', () async {
      final controller = await _opened(
        file: ulcFixtureFile.replaceFirst('Wiped pages: 4', 'Wiped pages: 9'),
      );

      expect(controller.error, UlcFailure.fileUnusable);
      expect(controller.fileProblem, UlcChallengeProblem.wipedPages);
      expect(controller.challenges, isNull);
    });

    test('a file that will not read is its own failure', () async {
      final built = _build();
      await built.controller.refresh();
      final row = built.controller.files.single;
      built.client.files.remove(ulcFixturePath);

      await built.controller.open(row);

      expect(built.controller.error, UlcFailure.readFailed);
    });
  });

  group('cracking', () {
    test(
      'fills the key segment by segment, in the order the walk runs',
      () async {
        // The order is the whole trick: a search needs exactly four unknown key
        // bytes, so the steps run from the most-erased nonce backwards and the
        // segments come out permuted. A page showing them appear in index order
        // would be showing something that never happens.
        final seen = <int>[];
        final engine = FakeUlcRecoverer();
        final controller = await _opened(engine: engine);
        controller.addListener(() {
          final active = controller.keyProgress.active;
          if (active != null && (seen.isEmpty || seen.last != active)) {
            seen.add(active);
          }
        });

        await controller.crack();

        expect(seen, [
          for (final wiped in ulcStepOrder) ulcSegmentForWiped[wiped],
        ]);
        expect(controller.key, ulcFixtureKey);
        expect(
          controller.keyProgress.segments.whereType<List<int>>(),
          hasLength(ulcSegments),
        );
        expect(controller.took, isNotNull);
      },
    );

    test('reports progress and the thread count', () async {
      final controller = await _opened();
      final overalls = <double>[];
      controller.addListener(
        () => overalls.add(controller.keyProgress.overall),
      );

      await controller.crack();

      expect(overalls, isNotEmpty);
      expect(controller.keyProgress.overall, 1);
      expect(controller.keyProgress.threads, 8);
    });

    test('a stopped run keeps what it found and hands it to the next one', () async {
      // Each sweep is minutes. Stop has to be a pause, not a reset - and the
      // only thing that makes it one is the next run being told what the first
      // got.
      final engine = FakeUlcRecoverer(stopAfterSegments: 2);
      final controller = await _opened(engine: engine);

      await controller.crack();

      expect(controller.key, isNull);
      expect(
        controller.error,
        isNull,
        reason: 'the user asked, so not an error',
      );
      final kept = controller.keyProgress.segments
          .whereType<List<int>>()
          .length;
      expect(kept, 2);

      // The same engine will now finish, because its stop limit counts what it
      // reports in one call, and this call is handed the two it already has.
      await controller.crack();

      expect(engine.calls, 2);
      expect(
        engine.lastFound!.whereType<List<int>>(),
        hasLength(2),
        reason: 'the resumed run is told which segments are already in',
      );
      expect(controller.key, ulcFixtureKey);
    });

    test('an exhausted sweep is not a verdict on the card', () async {
      final controller = await _opened(
        engine: FakeUlcRecoverer(outcome: UlcOutcome.nothingMatched),
      );

      await controller.crack();

      expect(controller.error, UlcFailure.nothingMatched);
      expect(controller.key, isNull);
    });

    test('an engine fault is reported as one', () async {
      final controller = await _opened(
        engine: FakeUlcRecoverer(outcome: UlcOutcome.engineFault),
      );

      await controller.crack();

      expect(controller.error, UlcFailure.engineFault);
    });

    test('refuses a card whose collection is unfinished', () async {
      final engine = FakeUlcRecoverer();
      final controller = await _opened(engine: engine, file: ulcPartialFile());

      await controller.crack();

      expect(
        engine.calls,
        0,
        reason: 'nothing to search with one unknown short',
      );
    });
  });

  // The surface that only exists while a search runs. Mutation-tested: before
  // these, stubbing `ProgressThrottle.shouldEmit` to false and replacing
  // `isCancelled` with `() => false` both left the suite green - a frozen
  // progress display and a dead Stop button, on a job that sits at one
  // percentage for a minute at a time.
  group('while a search runs', () {
    test('progress reaches the listeners, not just the fields', () async {
      final engine = GatedUlcRecoverer();
      final built = await _openedGated(engine);
      final controller = built.controller;

      var notifications = 0;
      controller.addListener(() => notifications++);

      final run = controller.crack();
      await engine.started;
      final before = notifications;

      // Several ticks of one step, far enough apart to clear the throttle's
      // floor. A bar that only moved when a segment landed would pass every
      // assertion about `overall` and still sit still for a whole sweep.
      for (final fraction in [0.1, 0.3, 0.6, 0.9]) {
        engine.emitProgress(0, fraction);
      }

      expect(
        notifications - before,
        greaterThanOrEqualTo(3),
        reason: 'each tick that moves the figure has to reach the page',
      );
      expect(controller.keyProgress.stepFraction, closeTo(0.9, 0.001));
      expect(controller.keyProgress.threads, 8);

      engine.finishFound();
      await run;
    });

    test('the estimate is withheld until the run has got somewhere', () async {
      final engine = GatedUlcRecoverer();
      final built = await _openedGated(engine);
      final controller = built.controller;

      final run = controller.crack();
      await engine.started;

      // The engine publishes its first tick at zero, so this is the state at
      // the start of every real search. Without the floor the estimate is
      // elapsed/0 - an Infinity that `Duration` refuses, inside the page's
      // build.
      engine.emitProgress(0, 0);
      expect(controller.remaining, isNull);
      expect(controller.elapsed, isNotNull);

      engine.emitProgress(1, 0.5);
      expect(
        controller.remaining,
        isNotNull,
        reason: 'and it does appear once there is enough of the run to divide',
      );

      engine.finishFound();
      await run;
    });

    test('Stop is a question the engine gets asked', () async {
      final engine = GatedUlcRecoverer();
      final built = await _openedGated(engine);
      final controller = built.controller;

      final run = controller.crack();
      await engine.started;

      expect(engine.askCancelled(), isFalse);

      controller.stop();

      expect(
        engine.askCancelled(),
        isTrue,
        reason:
            'read through the closure, not captured at the value it had when '
            'the search started',
      );
      expect(controller.stopping, isTrue);

      engine.finishStopped();
      await run;
      expect(controller.error, isNull, reason: 'the user asked for it');
    });

    test('a search that dies leaves nothing running on screen', () async {
      final engine = GatedUlcRecoverer();
      final built = await _openedGated(engine);
      final controller = built.controller;

      final run = controller.crack();
      await engine.started;
      engine.emitProgress(0, 0.4);
      engine.emitSegment(0);

      // An isolate killed without a result: Android's low-memory killer, or a
      // throw crossing the boundary. The engine's own failures arrive as a
      // status instead.
      engine.throwFromSearch();
      await run;

      expect(controller.error, UlcFailure.engineFault);
      expect(
        controller.keyProgress.active,
        isNull,
        reason:
            'or the page keeps scrambling a segment nothing is searching for, '
            'on a 70 ms timer that never cancels',
      );
      expect(
        controller.took,
        isNotNull,
        reason:
            'and the clock has to be stopped, or the page shows a climbing '
            'elapsed time and a countdown beside the error',
      );
      expect(controller.remaining, isNull);
      expect(
        controller.keyProgress.segments[ulcSegmentForWiped[ulcStepOrder[0]]],
        isNotNull,
        reason: 'what it did find is still worth keeping',
      );
    });
  });

  group('answers that are not keys', () {
    test('an all-zero key is refused where the sweep ends', () async {
      // Reachable: a card whose key pages are still erased, or a challenge file
      // in which two erase steps carry the same nonce, makes every sweep
      // confirm 00 00 00 00 - and the engine honestly reports a key. Writing it
      // would have the firmware authenticate with zeros, call that a restore,
      // and delete the challenge file.
      final controller = await _opened(
        engine: FakeUlcRecoverer(key: List.filled(ulcKeyBytes, 0)),
      );

      await controller.crack();

      expect(controller.error, UlcFailure.zeroKey);
      expect(
        controller.key,
        isNull,
        reason: 'nothing to offer to a card, so nothing on screen to Send',
      );
    });

    test('a late failure drops the prefix it was built on', () async {
      final engine = GatedUlcRecoverer();
      final built = await _openedGated(engine);
      final controller = built.controller;

      final run = controller.crack();
      await engine.started;
      engine.emitSegment(0);
      engine.emitSegment(1);
      engine.finishNothingMatched(2);
      await run;

      expect(controller.error, UlcFailure.nothingMatched);
      expect(controller.failedStep, 2);
      expect(
        controller.keyProgress.segments.whereType<List<int>>(),
        isEmpty,
        reason:
            'a sweep is exhaustive, so a later step finding nothing means the '
            'step before it matched the wrong candidate. Keeping the prefix '
            'would re-seed the same wrong bytes and fail at the same step for '
            'as long as the user kept pressing Resume.',
      );
    });

    test('a first-step failure keeps the file as the suspect', () async {
      final engine = GatedUlcRecoverer();
      final built = await _openedGated(engine);
      final controller = built.controller;

      final run = controller.crack();
      await engine.started;
      engine.finishNothingMatched(0);
      await run;

      expect(controller.failedStep, 0);
      expect(
        controller.keyProgress.segments.whereType<List<int>>(),
        isEmpty,
        reason: 'nothing had been found to throw away',
      );
    });
  });

  group('refusals that must not leave the page lying', () {
    test('a refused listing leaves no rows standing', () async {
      final built = _build();
      await built.controller.refresh();
      expect(built.controller.files, hasLength(1));

      built.client.listThrows[ulcRecoveryDir] = 'the SD card went away';
      await built.controller.refresh();

      expect(built.controller.error, UlcFailure.listFailed);
      expect(
        built.controller.files,
        isEmpty,
        reason:
            'rows under a refusal to list read as a working list, and tapping '
            'one only fails again',
      );
      expect(built.controller.canAct, isFalse);
    });

    test(
      'a refresh during a search is refused, and Stop still works',
      () async {
        final engine = GatedUlcRecoverer();
        final built = await _openedGated(engine);
        final controller = built.controller;

        final run = controller.crack();
        await engine.started;

        await controller.refresh();

        expect(
          controller.stage,
          UlcStage.cracking,
          reason:
              'the listing own finally would otherwise put the stage back to '
              'idle under a running search',
        );
        controller.stop();
        expect(
          engine.askCancelled(),
          isTrue,
          reason: 'which is what stop() cannot do once the stage has been overwritten',
        );

        engine.finishStopped();
        await run;
      },
    );

    test('opening another card during a search is refused', () async {
      final engine = GatedUlcRecoverer();
      final built = await _openedGated(engine);
      final controller = built.controller;
      final opened = controller.openedFile;

      final run = controller.crack();
      await engine.started;
      engine.emitSegment(0);

      await controller.open(controller.files.single);

      expect(controller.openedFile, opened);
      expect(
        controller.keyProgress.segments.whereType<List<int>>(),
        hasLength(1),
        reason:
            'a reopen mid-search resets the run while the search still holds '
            'callbacks into it, and the next segment it reported would land '
            'in the newly opened card key',
      );

      engine.finishStopped();
      await run;
    });
  });

  group('sending the key back', () {
    test(
      'writes the restore file the firmware reads, in its own folder',
      () async {
        final built = _build();
        await built.controller.refresh();
        await built.controller.open(built.controller.files.single);
        await built.controller.crack();

        await built.controller.save();

        final path = '$ulcRestoreDir/$ulcFixtureName';
        expect(built.controller.savedTo, path);
        expect(built.controller.error, isNull);
        final written = built.client.files[path]!;
        expect(written, contains('Filetype: ${UlcRestoreFile.filetype}'));
        expect(written, contains('UID: 04 15 91 0A 59 96 12'));
        expect(
          written,
          contains('Key: 92 1A AC 16 54 B8 D8 3A 66 9A 90 12 AE 7C 12 22'),
        );
      },
    );

    test('never deletes the challenge file', () async {
      // The firmware does that, and only after it has written the key onto the
      // card *and* proved it with an authentication. Those nonces are the only
      // way back to this card's key, so an app that tidied up on the strength
      // of never having checked would be destroying the one copy.
      final built = _build();
      await built.controller.refresh();
      await built.controller.open(built.controller.files.single);
      await built.controller.crack();

      await built.controller.save();

      expect(built.client.files, contains(ulcFixturePath));
      // Narrowed to the recovery folder rather than asserting no delete at all.
      // The blanket version also held because this fixture has no user
      // dictionary, so `upload` made no backup and had none to clean up - add
      // one and the test would fail on a legitimate `.bak` delete, under a name
      // that blamed the challenge file.
      expect(
        built.client.calls.where(
          (c) => c.startsWith('delete(') && c.contains(ulcRecoveryDir),
        ),
        isEmpty,
      );
    });

    test('adds the key to the Ultralight-C dictionary, after the restore file', () async {
      // After, deliberately: the restore file is the job, the dictionary is a
      // convenience. A dictionary that will not take the key must not stop the
      // card being restored.
      final built = _build();
      await built.controller.refresh();
      await built.controller.open(built.controller.files.single);
      await built.controller.crack();

      await built.controller.save();

      expect(built.controller.keyWasNewToDict, isTrue);
      expect(
        built.client.files[mfUltralightCKeyDict.user],
        '$ulcFixtureKeyHex\n',
      );
      final restoreAt = built.client.calls.indexWhere(
        (c) => c == 'write($ulcRestoreDir/$ulcFixtureName)',
      );
      final dictAt = built.client.calls.indexWhere(
        (c) => c == 'write(${mfUltralightCKeyDict.user})',
      );
      expect(restoreAt, greaterThanOrEqualTo(0));
      expect(dictAt, greaterThan(restoreAt));
    });

    test(
      'a key already in the dictionary is an answer, not a failure',
      () async {
        final client = UlcFakeClient()
          ..files[mfUltralightCKeyDict.system] = '$ulcFixtureKeyHex\n';
        final built = _build(client: client);
        await built.controller.refresh();
        await built.controller.open(built.controller.files.single);
        await built.controller.crack();

        await built.controller.save();

        expect(built.controller.error, isNull);
        expect(built.controller.keyWasNewToDict, isFalse);
        expect(
          built.client.files.containsKey(mfUltralightCKeyDict.user),
          isFalse,
          reason: 'nothing new, so nothing is rewritten',
        );
      },
    );

    test(
      'a restore file that will not write leaves the key on screen',
      () async {
        // It took minutes to find and retrying the write costs nothing, so the
        // one thing that must not happen is losing it.
        final client = UlcFakeClient()
          ..writeThrows['$ulcRestoreDir/$ulcFixtureName'] = StateError('full');
        final built = _build(client: client);
        await built.controller.refresh();
        await built.controller.open(built.controller.files.single);
        await built.controller.crack();

        await built.controller.save();

        expect(built.controller.error, UlcFailure.saveFailed);
        expect(built.controller.savedTo, isNull);
        expect(built.controller.key, ulcFixtureKey);
        expect(built.controller.stage, UlcStage.idle);
      },
    );

    test(
      'a dictionary that will not write still leaves the job done',
      () async {
        final client = UlcFakeClient()
          ..writeThrows[mfUltralightCKeyDict.user] = StateError('full');
        final built = _build(client: client);
        await built.controller.refresh();
        await built.controller.open(built.controller.files.single);
        await built.controller.crack();

        await built.controller.save();

        expect(built.controller.error, UlcFailure.dictFailed);
        expect(
          built.controller.savedTo,
          '$ulcRestoreDir/$ulcFixtureName',
          reason: 'the card can be restored either way',
        );
      },
    );

    test('does nothing without a key', () async {
      final controller = await _opened();

      await controller.save();

      expect(controller.savedTo, isNull);
    });
  });

  group('the link', () {
    test(
      'a dead binding refuses to act, and says so when it comes back',
      () async {
        final built = _build();
        await built.controller.refresh();
        expect(built.controller.canAct, isTrue);

        built.client.connected = false;
        await built.controller.refresh();

        expect(built.controller.canAct, isFalse);
      },
    );

    test('an event on the connection stream notifies', () async {
      // Without it the buttons stay enabled after the link drops and dead
      // after a reconnect, until some unrelated rebuild.
      final built = _build();
      var notified = 0;
      built.controller.addListener(() => notified++);

      built.client.announceLink();
      await Future<void>.delayed(Duration.zero);

      expect(notified, greaterThan(0));
    });

    test('a run that outlives the page does not notify it', () async {
      // Leaving mid-search is a pop, and a disposed ChangeNotifier that is
      // notified throws.
      final built = _build(autoDispose: false);
      await built.controller.refresh();
      await built.controller.open(built.controller.files.single);
      final run = built.controller.crack();
      built.controller.dispose();

      await expectLater(run, completes);
    });
  });

  // The app's own update closes the app, so it asks first while a recovery is
  // going on (#549). Read while the search is held or from inside the write,
  // because a count read only once it has ended is empty with the counting
  // gone too.
  group('a recovery, to the app update that would stop it', () {
    test('a search counts as key recovery while it runs', () async {
      final engine = GatedUlcRecoverer();
      final built = await _openedGated(engine);

      final run = built.controller.crack();
      await engine.started;

      expect(built.client.activity.running, [FlipperWork.keyRecovery]);

      engine.finishFound();
      await run;

      expect(built.controller.key, ulcFixtureKey);
      expect(built.client.activity.running, isEmpty);
    });

    test('a search that dies stops counting once it has', () async {
      final engine = GatedUlcRecoverer();
      final built = await _openedGated(engine);

      final run = built.controller.crack();
      await engine.started;

      expect(built.client.activity.running, [FlipperWork.keyRecovery]);

      engine.throwFromSearch();
      await run;

      expect(built.controller.error, UlcFailure.engineFault);
      expect(built.client.activity.running, isEmpty);
    });

    /// Cracks the fixture card over [client], then saves it, and says what was
    /// running at each write of the save.
    Future<({UlcController controller, List<List<FlipperWork>> during})>
    saveCounting(UlcFakeClient client) async {
      final built = _build(client: client);
      await built.controller.refresh();
      await built.controller.open(built.controller.files.single);
      await built.controller.crack();
      final during = <List<FlipperWork>>[];
      client.onWrite = (_) => during.add(client.activity.running);

      await built.controller.save();

      return (controller: built.controller, during: during);
    }

    test(
      'sending the key back counts as key recovery while it writes',
      () async {
        final client = UlcFakeClient();

        final saved = await saveCounting(client);

        expect(saved.controller.error, isNull);
        expect(
          saved.during,
          isNotEmpty,
          reason: 'the save has to reach the Flipper',
        );
        expect(saved.during, everyElement([FlipperWork.keyRecovery]));
        expect(client.activity.running, isEmpty);
      },
    );

    test('a refused save stops counting once it has ended', () async {
      final client = UlcFakeClient()
        ..writeThrows['$ulcRestoreDir/$ulcFixtureName'] = StateError('full');

      final saved = await saveCounting(client);

      expect(saved.controller.error, UlcFailure.saveFailed);
      expect(saved.during, isNotEmpty);
      expect(saved.during, everyElement([FlipperWork.keyRecovery]));
      expect(client.activity.running, isEmpty);
    });
  });
}
