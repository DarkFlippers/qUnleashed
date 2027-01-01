// The Ultralight-C recovery run: list the cards the firmware left nonces for,
// crack one, and hand the key back.
//
// Three devices' worth of state in one place, so the page can be a view of it:
// the Flipper's `.ulc_recovery` folder, the search running in another isolate,
// and the two writes that finish the job - the restore file the firmware reads
// the key out of, and the key dictionary.
//
// What this never does is delete a challenge file. Those nonces are the only way
// back to an erased card's key, and the firmware deletes them itself, after it
// has written the key onto the card *and* proved it with a real authentication.
// An app that tidied up on its own would be destroying the one copy on the
// strength of never having checked.
import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/foundation.dart';

import '../../../services/flipper_activity.dart';
import '../../../services/logging.dart';
import '../../../services/native.dart';
import '../../../services/progress_throttle.dart';
import '../../../services/telemetry/traced.dart';
import '../../../services/storage/key_dict_storage.dart';
import 'ulc_files.dart';
import 'ulc_recoverer.dart';

/// What the controller is busy with, for a toolbar that has to look alive.
enum UlcStage { idle, listing, loading, cracking, saving }

/// Why something stopped, in the words the page needs.
enum UlcFailure {
  /// The folder could not be listed: no SD card, a busy session, a dead link.
  /// Distinct from an empty folder, which is not a failure.
  listFailed,

  /// The challenge file could not be read off the device.
  readFailed,

  /// It was read and is not usable. [UlcController.fileProblem] says which way.
  fileUnusable,

  /// The card is mid-collection: fewer than four key pages erased, so no
  /// segment has a single unknown and there is nothing to search yet.
  ///
  /// Its own failure because the instruction is "finish it on the Flipper",
  /// which is nothing like the others.
  collectionUnfinished,

  /// No known generator behind the card's nonces.
  ///
  /// Not "this card is genuine", and the page must not say so: a chip nobody
  /// has catalogued and a nonce collected wrong both land here.
  noGenerator,

  /// A sweep ran to the end and found nothing. See [UlcOutcome.nothingMatched]
  /// for why this is not a verdict on the card.
  nothingMatched,

  /// The engine is missing, was built from other structs, or refused its
  /// arguments. Nothing the user does will help.
  engineFault,

  /// Every sweep confirmed an all-zero key.
  ///
  /// Its own failure because it is the one answer that is both honest and
  /// useless: an erased card accepts a zero key and proves it with a real
  /// authentication, so the firmware would delete the challenge file as though
  /// the card's own key had come home. Reported where the sweep ends rather
  /// than where the write is refused, so the user is not told to retry a write
  /// that cannot succeed.
  zeroKey,

  /// The key was recovered and the restore file could not be written. The key
  /// is still on screen, which is the thing worth saying: it took minutes to
  /// find and retrying the write costs nothing.
  saveFailed,

  /// The restore file landed and the dictionary write did not.
  ///
  /// Its own failure rather than folded into [saveFailed], because the card can
  /// be restored either way - the dictionary is a convenience and the restore
  /// file is the job.
  dictFailed,
}

/// What a running sweep publishes about itself, as one value.
///
/// Private: the public shape is [UlcKeyProgress], which adds the segments. This
/// is only the part that moves while one step runs.
typedef _Sweep = ({
  int? active,
  int step,
  double stepFraction,
  double overall,
  int threads,
});

/// Nothing running, nothing published.
const _Sweep _idleSweep = (
  active: null,
  step: 0,
  stepFraction: 0,
  overall: 0,
  threads: 0,
);

/// A card the firmware has left nonces for.
typedef UlcCardFile = ({
  String path,
  String name,

  /// Whether a key has already been delivered for this card, i.e. whether
  /// `.ulc_restore` already holds a file for it.
  ///
  /// Worth listing: a card in that state is waiting on a tap on the Flipper,
  /// not on another crack, and cracking it again would be minutes spent to
  /// produce a file that is already there.
  bool restoreWaiting,
});

/// What a recovery has produced so far, including the segments still to come.
typedef UlcKeyProgress = ({
  /// The segments recovered so far, in key order. A null is a segment not yet
  /// found - which is what lets the page show the key assembling rather than
  /// appearing.
  List<List<int>?> segments,

  /// Which segment is being searched for, or null when nothing is running.
  int? active,

  /// Which step of the walk that is, 0..3.
  ///
  /// Carried rather than derived: the engine computes it, and the page used to
  /// invert both permutation tables to get it back - by hand, in the widget
  /// layer, for a value that was being thrown away two layers up.
  int step,

  /// How far through the current search, 0..1.
  double stepFraction,

  /// How far through the whole recovery, 0..1.
  double overall,

  /// Workers the engine started, or 0 before it has said.
  int threads,
});

class UlcController extends ChangeNotifier {
  /// [throttle] is a seam, not a setting: the default one has a 150 ms floor,
  /// and a test that drives a search faster than real time would see every
  /// progress report dropped - which is indistinguishable from a page that
  /// never updates, the exact failure the floor has to not cause.
  UlcController({
    required FlipperClient client,
    UlcRecoverer? recoverer,
    ProgressThrottle? throttle,
  }) : this._(client, recoverer ?? NativeUlcRecoverer(), throttle);

  UlcController._(this._client, this._recoverer, ProgressThrottle? throttle)
    : _throttle = throttle ?? ProgressThrottle() {
    // [canAct] reads the liveness of a session binding, which changes outside
    // this notifier - so without this the buttons stay enabled after the link
    // drops and dead after a reconnect, until some unrelated rebuild. The
    // stream is broadcast and an error on it does not end it (CLAUDE.md), so
    // onError notifies rather than tearing the subscription down: a link that
    // failed is exactly when the enabled state has changed.
    _link = _client.connectionStream.listen(
      (_) => _changed(),
      onError: (_) => _changed(),
    );
  }

  /// The Flipper this run belongs to. Passed in rather than reached for, and
  /// required rather than defaulted, so a recovery cannot silently run against
  /// a different device from the one the page was opened on (ADR 0002).
  final FlipperClient _client;
  final UlcRecoverer _recoverer;

  UlcStage _stage = UlcStage.idle;
  UlcFailure? _error;
  UlcChallengeProblem? _fileProblem;

  UlcCardFile? _openedFile;
  UlcChallenges? _challenges;
  UlcLfsr _lfsr = UlcLfsr.none;

  List<List<int>?> _segments = List.filled(ulcSegments, null);

  /// The figures a running sweep publishes, as one value.
  ///
  /// Four fields written only together, read only together, and cleared in
  /// three places - which is where the fifth one would have been added to two
  /// of them.
  _Sweep _sweep = _idleSweep;
  bool _stopping = false;

  /// Running while a search is, so the page can show elapsed time and an
  /// estimate. Here rather than in the page because the page is rebuilt from
  /// this notifier and a clock of its own would be a second source of truth
  /// for when the run began.
  final Stopwatch _clock = Stopwatch();

  List<int>? _key;

  /// Where the restore file went, and whether the key was new to the
  /// dictionary - one value, because the second means nothing until the first
  /// is set and the page only ever reads it inside that test.
  ({String path, bool keyWasNew})? _saved;
  int? _failedStep;
  KeyDictBackup _dictBackup = KeyDictBackup.none;

  /// The dictionary read-modify-write for the open card, kept across a retry.
  KeyDictStorage? _dict;

  /// The rows, and the link that named them, as one value.
  ///
  /// Together rather than in two fields because the whole point is that they
  /// agree: a path is only meaningful against the device that listed it.
  ({List<UlcCardFile> files, FlipperSessionBinding binding})? _listing;

  StreamSubscription<dynamic>? _link;
  bool _disposed = false;

  /// Keeps the reported progress off the 60-per-second path. The engine
  /// republishes far more often than a bar can show.
  final ProgressThrottle _throttle;

  @override
  void dispose() {
    // A search outlives the page if the user leaves mid-flight, and a stop
    // takes a moment to land. Without this the notifyListeners() that follows
    // throws inside a future nobody is listening to.
    _disposed = true;
    _stopping = true;
    _link?.cancel();
    super.dispose();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// Runs [body] as this controller's one operation at a time, under [stage].
  ///
  /// One wrapper rather than four preludes, for the reason `seed_controller`
  /// gives for its own: the fourth copy was the one that forgot. Here two of the
  /// four did - and the symptom is not an exception. A second operation's
  /// `finally` puts the stage back to `idle` under a running search, after which
  /// `stop()` declines because the stage is no longer `cracking`, and a
  /// four-minute search cannot be cancelled at all. That is invisible in review
  /// and invisible in a passing suite, so the guard belongs somewhere an
  /// operation cannot be added without it.
  ///
  /// [body] keeps its own `catch`: what each failure means is its business, and
  /// the one thing they share is that the stage goes back when it is over.
  Future<void> _task(UlcStage stage, Future<void> Function() body) async {
    if (busy) return;
    _stage = stage;
    _error = null;
    _changed();
    try {
      await body();
    } finally {
      _stage = UlcStage.idle;
      _changed();
    }
  }

  /// Whether an operation is in flight, in one name rather than five spellings
  /// of a compare - the page had four of them and the controller had two.
  bool get busy => _stage != UlcStage.idle;

  UlcStage get stage => _stage;
  UlcFailure? get error => _error;

  /// Which way a challenge file was unusable, when [error] is
  /// [UlcFailure.fileUnusable].
  UlcChallengeProblem? get fileProblem => _fileProblem;

  List<UlcCardFile> get files => _listing?.files ?? const [];
  UlcCardFile? get openedFile => _openedFile;
  UlcChallenges? get challenges => _challenges;

  /// Which recurrence the open card's nonces come out of, once one has been
  /// read. Set even when the search then failed, because a failure does not
  /// invalidate it.
  UlcLfsr get lfsr => _lfsr;

  /// The sixteen bytes, once they are all in.
  ///
  /// Every low bit is clear: DES does not select those bits, so the card cannot
  /// tell this from the 2^16 keys that differ only there. It is the
  /// representative of that class and it authenticates, which is what the card
  /// cares about - it is **not** byte-for-byte the key the card shipped with,
  /// and anything that says "the key is" should say so.
  List<int>? get key => _key;

  /// Where the restore file was written, once it has been.
  String? get savedTo => _saved?.path;

  /// Whether the saved key was new to the Ultralight-C dictionaries, as of the
  /// save. False means it was already in one of them, which is an answer and
  /// not a failure.
  bool get keyWasNewToDict => _saved?.keyWasNew ?? false;

  /// How long the search took, once it is over. Shown because it is the figure
  /// a user wants before starting the next one.
  /// Derived from the clock rather than copied out of it, so the two cannot
  /// disagree: the clock is stopped exactly when a run is over, and reset when
  /// a card is closed or another is opened.
  Duration? get took =>
      _clock.isRunning || _clock.elapsedTicks == 0 ? null : _clock.elapsed;

  /// Which step a sweep ran out of candidates on, when [error] is
  /// [UlcFailure.nothingMatched].
  ///
  /// Worth telling apart: the first step failing means the file is not four
  /// nonces from one card, while a later one means the step before it matched
  /// the wrong candidate - and only the first of those is a reason to go and
  /// collect the challenges again.
  int? get failedStep => _failedStep;

  /// Where the copy of the previous dictionary stands, as of the last write.
  ///
  /// One value, not the pair of booleans this used to return: they were
  /// mutually exclusive, so between them they spelled three states and a fourth
  /// that could not happen.
  ///
  /// The firmware truncates the dictionary on the write's first frame, so when
  /// [UlcFailure.dictFailed] is reported this is the difference between "tap
  /// Retry" and "stop and check the card".
  KeyDictBackup get dictBackup => _dictBackup;

  /// How long the current search has been running, or zero when none is.
  Duration get elapsed => _clock.elapsed;

  /// Roughly how much longer, or null when there is nothing to base it on.
  ///
  /// Elapsed time scaled by the work left, which is the only estimate available:
  /// the engine publishes how much of the space it has claimed and nothing
  /// about how long a candidate takes on this machine.
  ///
  /// Deliberately rough, and the page says so. A search stops at whichever
  /// candidate the answer sits at, so a step can end at 3% - which makes the
  /// true remaining time a random variable this cannot know the draw of. Held
  /// back until a twentieth of the work is done, because before that the
  /// estimate swings by minutes between ticks and a number that jumps is worse
  /// than no number.
  Duration? get remaining {
    if (!_clock.isRunning || _sweep.overall < 0.05) return null;
    final total = _clock.elapsed.inMilliseconds / _sweep.overall;
    final left = total - _clock.elapsed.inMilliseconds;
    return left <= 0 ? Duration.zero : Duration(milliseconds: left.round());
  }

  /// Whether a stop has been asked for and has not landed yet.
  bool get stopping => _stopping;

  /// Whether the device can be acted on at all: the rows on screen were listed
  /// over a link that is still there.
  ///
  /// Not a judgement about any one file. A request made under a dead binding
  /// fails rather than retargeting whatever is connected now - flipperlib
  /// promises that - so holding the binding is what turns "these paths belong
  /// to a Flipper that has gone" into a refusal this page can report.
  bool get canAct => _listing?.binding.isAlive ?? false;

  /// The segments as the page sees them, rebuilt when they change rather than
  /// on every read: [keyProgress] is read several times per build, and a build
  /// happens on every progress report of a search that lasts minutes.
  List<List<int>?> _segmentsView = List.unmodifiable(
    List<List<int>?>.filled(ulcSegments, null),
  );

  /// The key as it stands, for a page that shows it assembling.
  UlcKeyProgress get keyProgress => (
    segments: _segmentsView,
    active: _sweep.active,
    step: _sweep.step,
    stepFraction: _sweep.stepFraction,
    overall: _sweep.overall,
    threads: _sweep.threads,
  );

  /// Lists the cards the firmware has left nonces for.
  ///
  /// A stage of its own, so the toolbar can say it is working: the answer is
  /// usually identical to what is already on screen, and without a word of it
  /// the button re-reads the folder and looks dead.
  Future<void> refresh() => _task(UlcStage.listing, _refresh);

  Future<void> _refresh() async {
    try {
      // Neither answer feeds the other, and flipperlib pipelines by default, so
      // these are one round trip on the link instead of two - on every page
      // open and every pull-to-refresh, which over BLE is visible.
      //
      // Started together, awaited in order. Not `.wait`: that wraps what a
      // future throws in a `ParallelWaitError`, and the listing's
      // `FlipperRpcStorageNotExistException` has to arrive as itself - it is
      // the one failure that means "no device has ever run this", which is not
      // a failure at all. Starting both before the first await is what
      // overlaps them on the link.
      final waitingRead = _restoreFolderNames();
      final listing = _client.storageList(
        ListRequest(path: ulcRecoveryDir),
        timeout: const Duration(seconds: 20),
      );
      final waiting = await waitingRead;
      final batch = await listing;
      final found = <UlcCardFile>[];
      for (final response in batch.items) {
        for (final file in response.file) {
          if (file.type != File_FileType.FILE) continue;
          if (!file.name.endsWith(ulcFileExtension)) continue;
          found.add((
            path: '$ulcRecoveryDir/${file.name}',
            name: file.name,
            restoreWaiting: waiting.contains(file.name),
          ));
        }
      }
      // By name, which is the UID: there is no useful time order here, and a
      // stable order means a list that does not jump between refreshes.
      found.sort((a, b) => a.name.compareTo(b.name));
      _listing = (
        files: List.unmodifiable(found),
        binding: _client.bindCurrentSession(),
      );
    } on FlipperRpcStorageNotExistException {
      // A device that has never run the recovery has no such folder. The one
      // failure that really is "nothing to do", and the firmware says so by
      // name rather than by an error string.
      _listing = (files: const [], binding: _client.bindCurrentSession());
    } catch (e) {
      LogService.error('[ULC] listing $ulcRecoveryDir failed: $e');
      _error = UlcFailure.listFailed;
      // Dropped rather than left standing. Rows from the previous listing under
      // a refusal to list reads as a working list of cards, and tapping one
      // only fails again - while `canAct` would still be answering for a
      // binding that may be exactly what failed.
      _listing = null;
    }
  }

  /// The file names already in `.ulc_restore`.
  ///
  /// Best-effort: a missing folder is the normal case, and a listing that fails
  /// costs a flag on a row rather than the run. Not worth a failure of its own -
  /// the row would simply not say a key is already waiting, and cracking again
  /// produces the same key.
  Future<Set<String>> _restoreFolderNames() async {
    try {
      final batch = await _client.storageList(
        ListRequest(path: ulcRestoreDir),
        timeout: const Duration(seconds: 20),
      );
      return {
        for (final response in batch.items)
          for (final file in response.file)
            if (file.type == File_FileType.FILE) file.name,
      };
    } on FlipperRpcStorageNotExistException {
      return const {};
    } catch (e) {
      LogService.caught('[ULC] listing $ulcRestoreDir failed: $e');
      return const {};
    }
  }

  /// Reads and parses one card's challenge file, and names its generator.
  ///
  /// The idle guard in [_task] is load-bearing here: `_resetRun` below clears
  /// the segments and `_stopping` while a search still holds callbacks into this
  /// controller, so an in-flight `_onSegment` would write one card's segments
  /// into the list the newly opened card is showing - and `save()` would then
  /// write that key under the new card's UID. Which is what
  /// `UlcChallengeProblem.uidMismatch` exists to prevent, arrived at from inside
  /// the app instead of from the file.
  Future<void> open(UlcCardFile file) =>
      _task(UlcStage.loading, () => _open(file));

  Future<void> _open(UlcCardFile file) async {
    _resetRun();
    _openedFile = file;
    _changed();
    try {
      // Bound to the session the rows were listed under, so a read cannot
      // retarget whatever is connected now - the path means nothing against a
      // different device.
      final bytes = await _bound(
        () => _client.storageReadChunked(
          file.path,
          timeout: const Duration(minutes: 1),
        ),
      );
      final read = UlcChallengeFile.parse(
        const Utf8Decoder(allowMalformed: true).convert(bytes),
        fileName: file.name,
      );
      _challenges = read.challenges;

      if (read.problem == UlcChallengeProblem.incomplete) {
        // The parsed file comes back with it, so the page can still name the
        // card and say how far the collection got.
        _error = UlcFailure.collectionUnfinished;
        return;
      }
      if (read.problem != null) {
        _fileProblem = read.problem;
        _error = UlcFailure.fileUnusable;
        _challenges = null;
        return;
      }

      // Named before anything is spent: the one answer worth showing without
      // running a search is that there is no known generator behind these
      // nonces, and that is a DES block rather than four sweeps.
      _lfsr = _recoverer.detectLfsr(_challenges!.erasedNonce);
      if (_lfsr == UlcLfsr.none) _error = UlcFailure.noGenerator;
    } on NativeEngineUnavailable catch (e) {
      // Before the general catch, and not folded into it: a library that did
      // not load is not a file that could not be read, and it is certainly not
      // "no generator this app knows is behind these challenges" - which is a
      // sentence about the user's card, printed over a fault in the build.
      LogService.error('[ULC] the recovery engine did not load: $e');
      _error = UlcFailure.engineFault;
    } catch (e) {
      LogService.error('[ULC] reading ${file.path} failed: $e');
      _error = UlcFailure.readFailed;
      _challenges = null;
    }
  }

  /// Closes the open card and goes back to the list.
  void close() {
    if (busy) return;
    _openedFile = null;
    _resetRun();
    _changed();
  }

  /// Runs the four searches.
  Future<void> crack() {
    final challenges = _challenges;
    if (challenges == null || !challenges.isComplete) {
      // The page disables the button for both of these, so reaching here means
      // that gate has drifted - and the symptom on screen is a button that does
      // nothing. Logged rather than reported: there is no sentence to show a
      // user about it, and silence is what made it hard to find.
      LogService.error(
        '[ULC] crack() with ${challenges == null ? "no challenges" : "an "
                  "incomplete set"}; the page should not have offered it',
      );
      return Future.value();
    }
    // Traced, like MIFARE recovery: ADR 0013 names "the operations a user waits
    // on" and four 2^28 sweeps is squarely one. Facts only, per §6 - the thread
    // count, how many segments came back, and which generator - never the key
    // or the UID.
    return _task(
      UlcStage.cracking,
      () => traced('ulc.recover', (trace) async {
        await _client.activity.run(
          FlipperWork.keyRecovery,
          () => _crack(challenges),
        );
        trace.note('threads', _sweep.threads);
        trace.note('segments', _segments.whereType<List<int>>().length);
        trace.note('generator', _lfsr.name);
        final failure = _error;
        if (failure != null) trace.failed(failure.name);
      }),
    );
  }

  Future<void> _crack(UlcChallenges challenges) async {
    _key = null;
    _saved = null;
    _failedStep = null;
    // The segments are deliberately kept: a run stopped at step three has three
    // of the four, each of which cost its own sweep, and the recoverer resumes
    // from them. [_resetRun] clears them, which `open` and `close` both call -
    // so they survive a Stop but not leaving the card.
    _sweep = _idleSweep;
    _stopping = false;
    _throttle.reset();
    _changed();

    _clock
      ..reset()
      ..start();
    try {
      final recovery = await _recoverer.recover(
        challenges: challenges,
        // Whatever a stopped run already found. The steps complete in order, so
        // this is a prefix of the walk and the search picks up from it.
        found: _segments,
        onProgress: _onProgress,
        onSegment: _onSegment,
        // Read rather than captured: the field moves while the search runs, and
        // a closure over the value would have frozen it at false.
        isCancelled: () => _stopping,
      );
      _lfsr = recovery.lfsr == UlcLfsr.none ? _lfsr : recovery.lfsr;

      switch (recovery.outcome) {
        case UlcOutcome.found:
          final key = recovery.key;
          if (key == null) {
            // Not reachable through `UlcRecoverer`'s contract - `found` carries
            // a key - but the record cannot say so, and a null here would reach
            // a card.
            LogService.error('[ULC] search reported found with no key');
            _error = UlcFailure.engineFault;
            break;
          }
          _key = List.unmodifiable(key);
          // The bars read as finished rather than as wherever the last
          // thousandth landed.
          _sweep = (
            active: null,
            step: ulcSegments - 1,
            stepFraction: 1,
            overall: 1,
            threads: _sweep.threads,
          );
        case UlcOutcome.stopped:
          // Not an error: the user asked. What was already found stays on
          // screen and is handed back to the next run as its base key, so the
          // sweeps that did finish are not spent again.
          break;
        case UlcOutcome.nothingMatched:
          _error = UlcFailure.nothingMatched;
          // The segments found before the failure are thrown away, which is the
          // one place this controller does throw a finished sweep away. A sweep
          // is exhaustive: if a later step found nothing, the step before it
          // matched the wrong candidate and seeded this one with wrong bytes.
          // Keeping them would re-seed the same wrong prefix on the next run
          // and fail at the same step for as long as the user kept pressing.
          _failedStep = recovery.failedStep;
          if ((recovery.failedStep ?? 0) > 0) {
            _segments.fillRange(0, _segments.length, null);
            _segmentsView = List.unmodifiable(_segments);
          }
        case UlcOutcome.noGenerator:
          _error = UlcFailure.noGenerator;
        case UlcOutcome.zeroKey:
          _error = UlcFailure.zeroKey;
        case UlcOutcome.engineFault:
          _error = UlcFailure.engineFault;
      }
    } catch (e) {
      // The engine's own failures come back as a status; this is for a library
      // this build cannot use, and for the isolate refusing to start, which
      // has shipped before and arrived as a search that never began.
      LogService.error('[ULC] search threw: $e');
      _error = UlcFailure.engineFault;
    } finally {
      // In the `finally` and not after the await: an isolate that dies without
      // a result - the low-memory killer, a throw crossing the boundary -
      // reaches the catch above, and a clock left running there is a page that
      // shows a climbing "about N left" next to the error, with the searching
      // segment still scrambling on its timer.
      _clock.stop();
      // Whatever happened, nothing is searching now - including on the catch
      // above, where a page left with an active segment keeps a timer rolling
      // fake hex under an error banner.
      _sweep = (
        active: null,
        step: _sweep.step,
        stepFraction: _sweep.stepFraction,
        overall: _sweep.overall,
        threads: _sweep.threads,
      );
      _stopping = false;
    }
  }

  /// Asks the running search to stop. It lands within one claimed slot, which
  /// is milliseconds.
  void stop() {
    if (_stage != UlcStage.cracking) return;
    _stopping = true;
    _changed();
  }

  void _onProgress(UlcProgress progress) {
    // Recorded whether or not it is published, so the next notification - from
    // the throttle or from a segment landing - carries the current figures
    // rather than stale ones.
    _sweep = (
      active: progress.segment,
      step: progress.step,
      stepFraction: progress.stepFraction,
      overall: progress.overall,
      threads: progress.threads,
    );
    // The step's own fraction drives the throttle rather than the overall one:
    // a step that finishes at 3% would otherwise move the overall figure by
    // less than the floor and the bar would sit still through a whole search.
    if (_throttle.shouldEmit(progress.stepFraction)) _changed();
  }

  void _onSegment(int segment, List<int> bytes) {
    _segments[segment] = List.unmodifiable(bytes);
    _segmentsView = List.unmodifiable(_segments);
    // Always notified, never throttled: this is the event the page is built
    // around, there are four of them in a whole run, and dropping one would
    // leave a segment looking unsolved until the next bar tick.
    _throttle.reset();
    _changed();
  }

  /// Writes the key where the Flipper will find it, and into the dictionary.
  ///
  /// The restore file first and the dictionary second, because the restore file
  /// is the job: it is what lets the firmware put the key back on the card. A
  /// dictionary write that fails afterwards is reported as its own failure with
  /// [savedTo] still set, because the card can be restored either way.
  Future<void> save() {
    final key = _key;
    final challenges = _challenges;
    if (key == null || challenges == null) return Future.value();
    return _task(
      UlcStage.saving,
      () => _client.activity.run(
        FlipperWork.keyRecovery,
        () => _save(key, challenges),
      ),
    );
  }

  Future<void> _save(List<int> key, UlcChallenges challenges) async {
    _dictBackup = KeyDictBackup.none;
    _changed();
    try {
      final path = UlcRestoreFile.pathFor(challenges.uid);
      await _bound(() async {
        // The folder first, best-effort. The firmware creates it when a
        // recovery starts, but a card whose challenges were collected on an
        // older build will not have it - and the RPC write opens with
        // CREATE_ALWAYS, which refuses a missing parent instead of making one.
        // The write then reported success and landed nothing, with the card's
        // key already erased. An "already there" is the mkdir case CLAUDE.md
        // blesses; anything that actually matters still surfaces from the write.
        try {
          await _client.storageMkdir(MkdirRequest(path: ulcRestoreDir));
        } catch (e) {
          LogService.caught('[ULC] mkdir $ulcRestoreDir: $e');
        }
        await _client.storageWriteChunked(
          path,
          utf8.encode(UlcRestoreFile.render(uid: challenges.uid, key: key)),
        );
      });
      _saved = (path: path, keyWasNew: false);
      // Inside the same stage as the write above, because it is another device
      // write and the page reads `stage` to know a write is in flight. Setting
      // the stage back between the two showed one frame of a finished save with
      // the dictionary write still running, and Send offered again under it.
      // Its failures are its own and do not reach the catch below.
      await _addToDictionary(key);
    } catch (e) {
      LogService.error('[ULC] writing the restore file failed: $e');
      _error = UlcFailure.saveFailed;
    }
  }

  /// Folds the key into the Ultralight-C user dictionary.
  ///
  /// Only once the restore file is on the card, and with a failure of its own:
  /// the dictionary is what lets the user read this card again later without the
  /// app, and it is not what the firmware needs to put the key back. So a
  /// dictionary that will not take it leaves [savedTo] set and the job done.
  Future<void> _addToDictionary(List<int> key) async {
    // One storage for the open card rather than one per save, which is what the
    // MIFARE caller does and for the reason its own `retrySave` gives: the
    // instance still holds every line the dictionary had, so a retry after a
    // truncated write repairs it from memory with no device read at all. A
    // fresh instance would re-read the truncated file and depend entirely on
    // the copy beside it.
    final dict = _dict ??= KeyDictStorage(_client, mfUltralightCKeyDict);
    try {
      await _bound(() async {
        // `load` is idempotent, so a retry re-enters this without re-reading
        // the file the failed write truncated - what the instance already holds
        // is the superset that repairs it.
        await dict.load();
        dict.registerKey(hexCompact(key));
        // The keys it actually wrote, which here is this one or none. Recorded
        // from the return rather than from `registerKey`, and only once the
        // write has landed: `registerKey` answers what this run intended, and
        // taking `keyWasNew` from it meant a failed upload printed "Added to
        // the Ultralight-C dictionary" directly above "it could not be added to
        // the dictionary", for a file the write had truncated. A throw from
        // here is a failure - `upload` lets a write error propagate rather than
        // reporting a false success - and leaves `keyWasNew` false.
        final added = await dict.upload();
        _saved = (path: _saved!.path, keyWasNew: added.isNotEmpty);
      });
    } catch (e) {
      LogService.error('[ULC] adding the key to the dictionary failed: $e');
      _error = UlcFailure.dictFailed;
    } finally {
      _dictBackup = dict.backup;
    }
  }

  /// Runs [body] against the session the rows on screen were listed under.
  ///
  /// A request made under a dead binding fails rather than retargeting whatever
  /// is connected now - flipperlib promises that - which is what turns "this
  /// path belongs to a Flipper that has gone" into an error this page reports
  /// instead of a write that landed somewhere else. With no listing yet there
  /// is nothing to bind to and the call goes out unbound, which is the shape
  /// every other caller in the app has.
  Future<T> _bound<T>(Future<T> Function() body) {
    final listing = _listing;
    return listing == null ? body() : listing.binding.run(body);
  }

  void _resetRun() {
    _challenges = null;
    _lfsr = UlcLfsr.none;
    _error = null;
    _fileProblem = null;
    _key = null;
    _saved = null;
    // So `took` reads as "no run yet" rather than as the previous card's.
    _clock.reset();
    _failedStep = null;
    _dictBackup = KeyDictBackup.none;
    _dict = null;
    _segments = List.filled(ulcSegments, null);
    _segmentsView = List.unmodifiable(_segments);
    _sweep = _idleSweep;
    _stopping = false;
  }
}
