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

import '../../../services/logging.dart';
import '../../../services/progress_throttle.dart';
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

  /// Another search is already running in this process.
  engineBusy,

  /// The engine is missing, or refused its arguments. Nothing the user does
  /// will help.
  engineFault,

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

/// A card the firmware has left nonces for.
typedef UlcCardFile = ({
  String path,
  String name,
  int size,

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

  /// How far through the current search, 0..1.
  double stepFraction,

  /// How far through the whole recovery, 0..1.
  double overall,

  /// Workers the engine started, or 0 before it has said.
  int threads,
});

class UlcController extends ChangeNotifier {
  UlcController({required FlipperClient client, UlcRecoverer? recoverer})
    : this._(client, recoverer ?? NativeUlcRecoverer());

  UlcController._(this._client, this._recoverer) {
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
  int? _activeSegment;
  double _stepFraction = 0;
  double _overall = 0;
  int _threads = 0;
  bool _stopping = false;

  /// Running while a search is, so the page can show elapsed time and an
  /// estimate. Here rather than in the page because the page is rebuilt from
  /// this notifier and a clock of its own would be a second source of truth
  /// for when the run began.
  final Stopwatch _clock = Stopwatch();

  List<int>? _key;
  String? _savedTo;
  bool _keyWasNewToDict = false;
  Duration? _took;

  /// The rows, and the link that named them, as one value.
  ///
  /// Together rather than in two fields because the whole point is that they
  /// agree: a path is only meaningful against the device that listed it.
  ({List<UlcCardFile> files, FlipperSessionBinding binding})? _listing;

  StreamSubscription<dynamic>? _link;
  bool _disposed = false;

  /// Keeps the reported progress off the 60-per-second path. The engine
  /// republishes far more often than a bar can show.
  final ProgressThrottle _throttle = ProgressThrottle();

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
  String? get savedTo => _savedTo;

  /// Whether the saved key was new to the Ultralight-C dictionaries, as of the
  /// save. False means it was already in one of them, which is an answer and
  /// not a failure.
  bool get keyWasNewToDict => _keyWasNewToDict;

  /// How long the search took, once it is over. Shown because it is the figure
  /// a user wants before starting the next one.
  Duration? get took => _took;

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
    if (!_clock.isRunning || _overall < 0.05) return null;
    final total = _clock.elapsed.inMilliseconds / _overall;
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

  /// The key as it stands, for a page that shows it assembling.
  UlcKeyProgress get keyProgress => (
    segments: List.unmodifiable(_segments),
    active: _activeSegment,
    stepFraction: _stepFraction,
    overall: _overall,
    threads: _threads,
  );

  /// Lists the cards the firmware has left nonces for.
  Future<void> refresh() async {
    // A stage, so the toolbar can say it is working: the answer is usually
    // identical to what is already on screen, and without a word of it the
    // button re-reads the folder and looks dead.
    _stage = UlcStage.listing;
    _error = null;
    _changed();
    try {
      final waiting = await _restoreFolderNames();
      final batch = await _client.storageList(
        ListRequest(path: ulcRecoveryDir),
        timeout: const Duration(seconds: 20),
      );
      final found = <UlcCardFile>[];
      for (final response in batch.items) {
        for (final file in response.file) {
          if (file.type != File_FileType.FILE) continue;
          if (!file.name.endsWith(ulcFileExtension)) continue;
          found.add((
            path: '$ulcRecoveryDir/${file.name}',
            name: file.name,
            size: file.size,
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
    } finally {
      _stage = UlcStage.idle;
      _changed();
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
  Future<void> open(UlcCardFile file) async {
    _stage = UlcStage.loading;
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
    } catch (e) {
      LogService.error('[ULC] reading ${file.path} failed: $e');
      _error = UlcFailure.readFailed;
      _challenges = null;
    } finally {
      _stage = UlcStage.idle;
      _changed();
    }
  }

  /// Closes the open card and goes back to the list.
  void close() {
    if (_stage == UlcStage.cracking) return;
    _openedFile = null;
    _resetRun();
    _changed();
  }

  /// Runs the four searches.
  Future<void> crack() async {
    final challenges = _challenges;
    if (challenges == null || !challenges.isComplete) return;
    if (_stage == UlcStage.cracking) return;

    _stage = UlcStage.cracking;
    _error = null;
    _key = null;
    _savedTo = null;
    _took = null;
    // The segments are deliberately kept: a run stopped at step three has three
    // of the four, each of which cost its own sweep, and the recoverer resumes
    // from them. Only a different card clears them, which [_resetRun] does.
    _activeSegment = null;
    _stepFraction = 0;
    _overall = 0;
    _threads = 0;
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
      _clock.stop();
      _took = _clock.elapsed;
      _lfsr = recovery.lfsr == UlcLfsr.none ? _lfsr : recovery.lfsr;
      _activeSegment = null;

      switch (recovery.outcome) {
        case UlcOutcome.found:
          _key = recovery.key;
          _overall = 1;
          _stepFraction = 1;
        case UlcOutcome.stopped:
          // Not an error: the user asked. What was already found stays on
          // screen and is handed back to the next run as its base key, so the
          // sweeps that did finish are not spent again.
          break;
        case UlcOutcome.nothingMatched:
          _error = UlcFailure.nothingMatched;
        case UlcOutcome.noGenerator:
          _error = UlcFailure.noGenerator;
        case UlcOutcome.engineBusy:
          _error = UlcFailure.engineBusy;
        case UlcOutcome.engineFault:
          _error = UlcFailure.engineFault;
      }
    } catch (e) {
      // The engine's own failures come back as a status; this is for the
      // isolate refusing to start, which has shipped before and arrived as a
      // search that never began.
      LogService.error('[ULC] search for ${challenges.uidHex} threw: $e');
      _error = UlcFailure.engineFault;
    } finally {
      _stopping = false;
      _stage = UlcStage.idle;
      _changed();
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
    _activeSegment = progress.segment;
    _threads = progress.threads;
    // The step's own fraction drives the throttle rather than the overall one:
    // a step that finishes at 3% would otherwise move the overall figure by
    // less than the floor and the bar would sit still through a whole search.
    if (!_throttle.shouldEmit(progress.stepFraction)) {
      // Still recorded, so the next notification carries the current figure
      // rather than a stale one.
      _stepFraction = progress.stepFraction;
      _overall = progress.overall;
      return;
    }
    _stepFraction = progress.stepFraction;
    _overall = progress.overall;
    _changed();
  }

  void _onSegment(int segment, List<int> bytes) {
    _segments[segment] = List.unmodifiable(bytes);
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
  Future<void> save() async {
    final key = _key;
    final challenges = _challenges;
    if (key == null || challenges == null) return;
    if (_stage == UlcStage.saving) return;

    _stage = UlcStage.saving;
    _error = null;
    _changed();
    try {
      final path = UlcRestoreFile.pathFor(challenges.uid);
      await _bound(
        () => _client.storageWriteChunked(
          path,
          utf8.encode(UlcRestoreFile.render(uid: challenges.uid, key: key)),
        ),
      );
      _savedTo = path;
    } catch (e) {
      LogService.error('[ULC] writing the restore file failed: $e');
      _error = UlcFailure.saveFailed;
      return;
    } finally {
      // Set here as well as at the end, because the return above skips the rest
      // and a stage left at `saving` is a page stuck behind a spinner.
      _stage = UlcStage.idle;
      _changed();
    }

    await _addToDictionary(key);
  }

  /// Folds the key into the Ultralight-C user dictionary.
  ///
  /// Only once the restore file is on the card, and with a failure of its own:
  /// the dictionary is what lets the user read this card again later without the
  /// app, and it is not what the firmware needs to put the key back. So a
  /// dictionary that will not take it leaves [savedTo] set and the job done.
  Future<void> _addToDictionary(List<int> key) async {
    _stage = UlcStage.saving;
    _changed();
    try {
      final dict = KeyDictStorage(_client, mfUltralightCKeyDict);
      await _bound(() async {
        await dict.load();
        _keyWasNewToDict = dict.registerKey(_formatKey(key));
        // Returns the keys it added, which is only ever this one here - and
        // whether it was new was already answered by registerKey. What matters
        // is that a throw from here is a failure: `upload` lets a write error
        // propagate rather than reporting a false success.
        await dict.upload();
      });
    } catch (e) {
      LogService.error('[ULC] adding the key to the dictionary failed: $e');
      _error = UlcFailure.dictFailed;
    } finally {
      _stage = UlcStage.idle;
      _changed();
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

  /// A key as the dictionary spells one: unspaced upper-case hex, which is what
  /// the firmware's `keys_dict` reads and what [KeyDictStorage] deduplicates on.
  static String _formatKey(List<int> key) =>
      key.map((b) => b.toRadixString(16).toUpperCase().padLeft(2, '0')).join();

  void _resetRun() {
    _challenges = null;
    _lfsr = UlcLfsr.none;
    _error = null;
    _fileProblem = null;
    _key = null;
    _savedTo = null;
    _keyWasNewToDict = false;
    _took = null;
    _segments = List.filled(ulcSegments, null);
    _activeSegment = null;
    _stepFraction = 0;
    _overall = 0;
    _threads = 0;
    _stopping = false;
  }
}
