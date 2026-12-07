// Drives `qunleashed_ulcbrute`: four searches, in the order the nonces allow,
// each feeding the next.
//
// The whole recovery runs on the app host. The Flipper only ever collected the
// nonces, and it cannot crack them - which is why a card is left with its key
// erased until this runs. See `lib/modules/cpp/ulcbrute/BUILD_NOTES.md`.
import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../../../services/logging.dart';
import '../../../services/native.dart';
import 'ulc_files.dart';

/// Which recurrence a card's nonces satisfy, from `enum ulcbrute_lfsr`.
enum UlcLfsr {
  /// Neither recurrence held: a genuine card, a chip nobody has catalogued, or
  /// a nonce collected wrong. Never to be reported as "genuine" on its own.
  none(0),

  /// Giantec GT23SC4489 and other ULCG parts.
  ulcg(1),

  /// USCUID-UL and the Feiju FJ8010, which use the MIFARE Classic recurrence.
  mifareClassic(2);

  const UlcLfsr(this.code);

  final int code;

  static UlcLfsr fromCode(int code) => values.firstWhere(
    (l) => l.code == code,
    orElse: () {
      // A code this build has no name for is a generator the C side added and
      // this enum did not, which is a build that disagrees with itself - not
      // the "nothing recognised" answer it is about to be reported as. There
      // is no better value to return, so the line is the whole record of it.
      LogService.caught(
        '[ULC] the engine named generator $code, which this build has no '
        'name for; reporting it as unrecognised',
      );
      return UlcLfsr.none;
    },
  );

  /// What to call it on screen.
  String get label => switch (this) {
    UlcLfsr.ulcg => 'ULCG',
    UlcLfsr.mifareClassic => 'MIFARE Classic',
    // No l10n key: the page never renders this arm - a card with no
    // generator fails to `UlcFailure.noGenerator`, whose sentence is
    // localized and says the same thing at length. Kept as a label
    // for the log and for a switch that must stay exhaustive.
    UlcLfsr.none => 'unrecognised',
  };
}

/// How a recovery ended.
///
/// The five conditions this app's three native engines share keep one meaning
/// across all of them - see `seedOutcomeFor` for the same mapping on the other
/// side.
enum UlcOutcome {
  /// Sixteen bytes came back and every segment was confirmed by its own nonce.
  found,

  /// The caller asked it to stop.
  stopped,

  /// A sweep ran to the end and nothing matched.
  ///
  /// **Not a verdict on the card.** For a card whose generator really is the one
  /// detected, with its nonces intact, a key exists and an exhaustive sweep
  /// finds it. So this means the nonces are not all from this card, one was read
  /// mid-erase, or the file was mis-parsed. The first segment to fail indicts
  /// the file; a later one indicts the segment before it.
  nothingMatched,

  /// No known recurrence behind the fully erased nonce, so there is nothing to
  /// test a candidate against.
  noGenerator,

  /// Every sweep confirmed an all-zero key.
  ///
  /// Honest and useless: 2TDEA with both halves zero is what a card whose key
  /// pages are still erased encrypts under, and a challenge file in which two
  /// erase steps carry the same nonce produces it too. The card accepts that
  /// key and proves it with a real authentication, so writing it would have the
  /// firmware delete the challenge file as though the card's own key had come
  /// home.
  ///
  /// Classified here rather than by the caller, because this is the only place
  /// that knows which segments this run confirmed - and because an answer that
  /// is not a key should not reach a caller as one. ADR 0008: classify at the
  /// boundary, then switch exhaustively.
  zeroKey,

  /// The library is missing, a symbol is not in it, or it refused the arguments.
  /// Nothing the user does will help.
  engineFault,
}

/// What a running recovery reports.
typedef UlcProgress = ({
  /// Which of the four searches is running, 0..3, in the order they are run.
  int step,

  /// The key segment it is filling, 0..3. Not equal to [step] - see
  /// [ulcSegmentForWiped].
  int segment,

  /// How far through this search, 0..1.
  double stepFraction,

  /// How far through the whole recovery, 0..1.
  ///
  /// Steps are equal shares, which is honest about the work remaining and not
  /// about the time: a search stops at whichever index its answer sits at, so a
  /// step can finish at 3% and the figure jumps. Better that than a bar that
  /// pretends to know.
  double overall,

  /// Workers the engine actually started, or 0 before it has said.
  int threads,
});

/// The result of a whole recovery.
typedef UlcRecovery = ({
  UlcOutcome outcome,

  /// The sixteen bytes, on [UlcOutcome.found] only.
  ///
  /// Every low bit is clear. DES does not select those bits, so the card cannot
  /// tell this key from the 2^16 others that differ only there - this is the
  /// representative of that class, it is **not** byte-for-byte the key the card
  /// shipped with, and it authenticates, which is what matters.
  List<int>? key,

  /// Which recurrence was detected, for the page to name. Set even when the
  /// search then failed, because that is the one fact a failure does not
  /// invalidate.
  UlcLfsr lfsr,

  /// The step that failed, on [UlcOutcome.nothingMatched]. The first step
  /// indicts the file; a later one indicts the step before it.
  int? failedStep,
});

UlcRecovery _recoveryOf(
  UlcOutcome outcome, {
  List<int>? key,
  UlcLfsr lfsr = UlcLfsr.none,
  int? failedStep,
}) => (outcome: outcome, key: key, lfsr: lfsr, failedStep: failedStep);

/// Which key segment the nonce taken at each erase step can recover, indexed by
/// how many key pages were zeroed - which is how the challenge file keys its
/// nonces.
///
/// `ULCBRUTE_SEGMENT_FOR_WIPED` in `ulcbrute.h`, retyped; this project has no
/// code generation, so `ulc_recoverer_test.dart` reads the macro out of the
/// header and compares, which is what holds the two together.
///
/// A search needs exactly four unknown key bytes, so the walk runs *downwards*:
/// with three pages zeroed, three segments are known to be zero and the one
/// still intact is the only unknown. Each answer then unlocks the nonce before
/// it. The permutation is not the identity because each 8-byte half of the key
/// sits in its pages in reverse byte order.
const ulcSegmentForWiped = [2, 3, 0, 1];

/// The steps in the order they must run: most erased first.
const ulcStepOrder = [3, 2, 1, 0];

abstract class UlcRecoverer {
  /// Which recurrence a card's nonces come out of.
  ///
  /// Cheap - one DES block - and on the interface because a page names the
  /// generator before offering to spend minutes on a search, and because
  /// [UlcLfsr.none] is the one answer worth showing without running anything.
  ///
  /// The nonce it needs is the one taken with the key already *gone*. See the
  /// implementation for why, and for what passing the wrong one looks like.
  UlcLfsr detectLfsr(List<int> erasedNonce);

  /// Recovers the key [challenges] was collected for.
  ///
  /// [onProgress] is called only once a search has begun publishing.
  /// [onSegment] is called as each segment's four bytes come back, so a page can
  /// show the key assembling rather than only its end.
  /// [isCancelled] is polled on the same timer; a stop reaches the engine within
  /// one claimed slot, which is milliseconds.
  /// [found] is the segments a previous run already recovered, in key order,
  /// with a null for each one still missing. Pass it to resume: the steps those
  /// segments came from are skipped and the rest start with them in place.
  ///
  /// Resuming matters because a search is minutes and Stop is a button. The
  /// steps complete strictly in order, so what a caller holds is always a
  /// prefix - and this takes the segments rather than a step number so a caller
  /// cannot hand over a count that disagrees with the bytes it has.
  Future<UlcRecovery> recover({
    required UlcChallenges challenges,
    List<List<int>?>? found,
    void Function(UlcProgress progress)? onProgress,
    void Function(int segment, List<int> bytes)? onSegment,
    bool Function()? isCancelled,
  });
}

typedef _DetectNative = Int32 Function(Pointer<Uint8> nonce);
typedef _DetectDart = int Function(Pointer<Uint8> nonce);

typedef _SegmentNative = Int32 Function(
  Pointer<Uint8> nonce,
  Pointer<Uint8> baseKey,
  Int32 segment,
  Int32 lfsr,
  Int32 threads,
  Pointer<NativeProgress> progress,
  Pointer<Uint8> outKey,
);

typedef _SegmentDart = int Function(
  Pointer<Uint8> nonce,
  Pointer<Uint8> baseKey,
  int segment,
  int lfsr,
  int threads,
  Pointer<NativeProgress> progress,
  Pointer<Uint8> outKey,
);

typedef _Uint32Native = Uint32 Function();
typedef _Uint32Dart = int Function();
typedef _Int32Native = Int32 Function();
typedef _Int32Dart = int Function();

/// `enum ulcbrute_status`, retyped. A code the C side adds without a case here
/// lands in [UlcOutcome.engineFault], which reads as "this build is wrong"
/// rather than as an answer about the card.
const _statusOk = 0;
const _statusBadArgs = -2;
const _statusStopped = -3;
const _statusNotFound = -10;

/// Maps a native status to an outcome. Its own function so the mapping can be
/// tested: everything around it needs a loaded engine and an isolate.
@visibleForTesting
UlcOutcome ulcOutcomeFor(int status) => switch (status) {
  _statusOk => UlcOutcome.found,
  _statusStopped => UlcOutcome.stopped,
  _statusNotFound => UlcOutcome.nothingMatched,
  // Everything else, including ULCBRUTE_BAD_ARGS and the ULCBRUTE_BUSY this
  // engine never returns, is "the build is wrong" rather than an answer about
  // the card - which is the safe direction to be wrong in.
  _ => UlcOutcome.engineFault,
};

/// How often the caller looks at the channel. The engine republishes far more
/// often, so this sets how fresh the bar is and how quickly a Stop lands.
const _pollInterval = Duration(milliseconds: 200);

class NativeUlcRecoverer implements UlcRecoverer {
  @override
  Future<UlcRecovery> recover({
    required UlcChallenges challenges,
    List<List<int>?>? found,
    void Function(UlcProgress progress)? onProgress,
    void Function(int segment, List<int> bytes)? onSegment,
    bool Function()? isCancelled,
  }) async {
    if (!challenges.isComplete) {
      // The caller is meant to have refused this already - a half-collected
      // card has no segment with a single unknown - so reaching here is a bug
      // rather than a card's situation.
      LogService.error(
        '[ULC] asked to recover a card with only '
        '${challenges.wipedPages} page(s) erased',
      );
      return _recoveryOf(UlcOutcome.engineFault);
    }

    // Once per process, before the first sweep of a session. From here a
    // packaging fault and a wrong answer arrive identically - as "nothing
    // matched" after four full sweeps - and the sentence that goes with that
    // blames the card and the challenge file, which is the one file the card's
    // key is still recoverable from. Milliseconds, against minutes of sweeping
    // towards an answer that could not be right.
    // Off the calling isolate. `recover` runs on whichever isolate asked - the
    // UI one - and only the sweep itself is spawned, so reading this inline
    // blocked the interface for the whole known-answer run: 15.3 ms measured on
    // a desktop core, so roughly 40-70 ms and two to four dropped frames on a
    // phone, at the instant the user taps Start. Once per process either way,
    // because the memo lives in the isolate that ran it.
    final selfTestStatus = await Isolate.run(NativeUlcRecoverer.selfTest);
    if (selfTestStatus != 0) {
      LogService.error(
        '[ULC] the engine failed its own known-answer tests with status '
        '$selfTestStatus; refusing to search',
      );
      return _recoveryOf(UlcOutcome.engineFault);
    }

    final lfsr = detectLfsr(challenges.erasedNonce);
    if (lfsr == UlcLfsr.none) {
      return _recoveryOf(UlcOutcome.noGenerator);
    }

    // Allocated on this side: the poll timer has to read it while the other
    // isolate is blocked inside the engine. Native memory is process-scoped, so
    // only the address crosses.
    final channel = calloc<NativeProgress>();
    final threads = _threads;

    // The key as far as it is known, which is also what the card itself holds:
    // the recovered segments in place and zeros everywhere else.
    final key = Uint8List(ulcKeyBytes);
    final firstStep = resumeStep(key, found);

    var step = firstStep;
    var lastPermille = -1;
    final poll = Timer.periodic(_pollInterval, (_) {
      if (isCancelled?.call() ?? false) channel.ref.abort = 1;
      if (onProgress == null || channel.ref.started == 0) return;
      // Only when it moved. Each call becomes a notifyListeners() and a page
      // rebuild, and the sweep publishes far more often than it changes a
      // thousandth.
      final permille = channel.ref.permille;
      if (permille == lastPermille) return;
      lastPermille = permille;
      onProgress(
        _progressAt(step, permille / 1000, channel.ref.threadsStarted),
      );
    });

    try {
      for (step = firstStep; step < ulcStepOrder.length; step++) {
        final wiped = ulcStepOrder[step];
        final segment = ulcSegmentForWiped[wiped];

        // Zeroed per step rather than per recovery: `started` and `permille`
        // belong to one search, and `abort` is never cleared by the engine - so
        // a channel carried over would make the second search refuse at once.
        // A cancel between steps is caught below instead.
        if (isCancelled?.call() ?? false) {
          return _recoveryOf(UlcOutcome.stopped, lfsr: lfsr);
        }
        channel.ref
          ..permille = 0
          ..abort = 0
          ..started = 0
          ..threadsStarted = 0;
        lastPermille = -1;

        final result = await _spawnSearch(
          _UlcPayload(
            nonce: Uint8List.fromList(challenges.nonces[wiped]),
            baseKey: Uint8List.fromList(key),
            segment: segment,
            lfsr: lfsr.code,
            threads: threads,
            channelAddress: channel.address,
          ),
        );

        final status = result.status;
        final outcome = ulcOutcomeFor(status);
        if (outcome != UlcOutcome.found) {
          if (outcome == UlcOutcome.engineFault) {
            // The raw code, because the outcome collapses several of them.
            LogService.error(
              '[ULC] engine returned status $status for segment $segment of '
              '${challenges.uidHex}',
            );
          }
          return _recoveryOf(
            outcome,
            lfsr: lfsr,
            failedStep: outcome == UlcOutcome.nothingMatched ? step : null,
          );
        }

        // Copied back here rather than written through from the isolate: a
        // Uint8List crosses as a copy, so the one the search filled is not
        // this one. Each step's answer has to land here before the next step
        // reads it as its base key.
        key.setAll(0, result.key!);

        onSegment?.call(
          segment,
          key.sublist(
            segment * ulcSegmentBytes,
            segment * ulcSegmentBytes + ulcSegmentBytes,
          ),
        );
        // The step is over, so publish its end rather than leaving the bar at
        // whatever thousandth the answer happened to land on.
        onProgress?.call(_progressAt(step, 1, channel.ref.threadsStarted));
      }
      if (key.every((byte) => byte == 0)) {
        LogService.error(
          '[ULC] every sweep confirmed an all-zero key, '
          'which an erased card accepts and proves',
        );
        return _recoveryOf(UlcOutcome.zeroKey, lfsr: lfsr);
      }
      return _recoveryOf(UlcOutcome.found, key: List.of(key), lfsr: lfsr);
    } finally {
      poll.cancel();
      calloc.free(channel);
    }
  }

  /// Seeds [key] from [found] and answers which step to start at.
  ///
  /// The steps complete in order, so the segments a caller holds are a prefix of
  /// the walk - and the step to resume at is however many of them there are. A
  /// gap would mean a step reported a segment the step before it had not found,
  /// which cannot happen; resuming stops at the first gap and anything past it
  /// is discarded rather than trusted, because searching with a base key whose
  /// earlier segment is still zero finds nothing four times.
  ///
  /// Visible for testing because it is the one function here that decides which
  /// searches to *skip*, and the Dart suite cannot reach it through [recover]
  /// without a native library: a count one too high leaves the unsearched
  /// segments zero and still returns [UlcOutcome.found], and a key with zeros
  /// in it passes `UlcRestoreFile.render`'s guard, which only refuses an
  /// all-zero one. That key would be written onto a card whose own key is
  /// already erased.
  @visibleForTesting
  static int resumeStep(Uint8List key, List<List<int>?>? found) {
    if (found == null) return 0;
    var step = 0;
    for (; step < ulcStepOrder.length; step++) {
      final segment = _segmentOfStep(step);
      final bytes = found.length > segment ? found[segment] : null;
      if (bytes == null || bytes.length != ulcSegmentBytes) break;
      key.setAll(segment * ulcSegmentBytes, bytes);
    }
    return step;
  }

  UlcProgress _progressAt(int step, double stepFraction, int threads) {
    final clamped = stepFraction.clamp(0.0, 1.0);
    return (
      step: step,
      segment: _segmentOfStep(step),
      stepFraction: clamped,
      // Against the whole four rather than the steps left to do: a resumed run
      // that starts at step 3 should show a bar three quarters along, not one
      // starting again from nothing.
      overall: (step + clamped) / ulcStepOrder.length,
      threads: threads,
    );
  }

  /// Synchronous and cheap - one DES block - so it runs on the calling isolate.
  /// The nonce it needs is the one taken with the key already *gone*: a card
  /// with an all-zero key encrypts under 2TDEA with both halves zero, which
  /// collapses to a single DES pass, so this needs no key knowledge at all.
  /// Passing the intact-key nonce instead reports [UlcLfsr.none] for every card.
  ///
  /// Throws [NativeEngineUnavailable] when the engine did not load, rather than
  /// answering [UlcLfsr.none]. Those two are the one pair of states this feature
  /// must never conflate: "no generator this app knows is behind these
  /// challenges" is a sentence about the user's card, and printing it over a
  /// packaging fault tells them a recoverable card cannot be recovered. The
  /// callers classify it - `UlcController.open` and `crack` both have a failure
  /// that says the build is wrong.
  @override
  UlcLfsr detectLfsr(List<int> erasedNonce) {
    final nonce = calloc<Uint8>(ulcNonceBytes);
    try {
      nonce.asTypedList(ulcNonceBytes).setAll(0, erasedNonce);
      final detect = lookupNativeFunction(
        () => openUlcbruteNativeLibrary()
            .lookupFunction<_DetectNative, _DetectDart>(
              'qunleashed_ulc_detect_lfsr',
            ),
      );
      return UlcLfsr.fromCode(detect(nonce));
    } finally {
      calloc.free(nonce);
    }
  }

  /// Spawns one search with [payload] as the only thing the sent closure can
  /// reach.
  ///
  /// Its own method, and that is the point - do not inline it. A Dart closure
  /// captures the context of the scope it is written in, not merely the
  /// variables it names, so written beside `isCancelled` it would also carry
  /// whatever that closes over. In the MIFARE recoverer that reached a
  /// FlipperClient holding a Future, which cannot cross an isolate boundary, so
  /// every attack was rejected before any native code ran. The note on
  /// `spawnAttackIsolate` in services/native.dart is the full account.
  static Future<_SegmentFound> _spawnSearch(_UlcPayload payload) =>
      spawnAttackIsolate(_searchInIsolate, payload);

  /// Which segment the walk's [step] recovers.
  ///
  /// The composition of the two permutations, in one place: the walk runs from
  /// the most-erased nonce backwards, and the segment each nonce constrains is
  /// not the step's own number.
  static int _segmentOfStep(int step) => ulcSegmentForWiped[ulcStepOrder[step]];

  /// Workers to ask for.
  ///
  /// From the engine rather than `Platform.numberOfProcessors`, for the reason
  /// `faaccrack_bridge.c` gives for its own copy: on Android the VM's figure is
  /// not reliably the count an app may use. 0 means "pick a default".
  ///
  /// Every core, as the other two engines do. It is the right trade here too: a
  /// recovery is minutes rather than hours, it runs in its own isolate so the UI
  /// thread keeps its own core's worth of time, and halving the threads doubles
  /// a wait the user is watching.
  /// `static final` is lazy in Dart, so this is the memo as well as the value:
  /// one member instead of a nullable field, a getter and a filler.
  static final int _threads = _askThreadCount();

  static int _askThreadCount() {
    try {
      final count = lookupNativeFunction(
        () => openUlcbruteNativeLibrary()
            .lookupFunction<_Uint32Native, _Uint32Dart>(
              'qunleashed_ulc_cpu_count',
            ),
      )();
      if (count > 0) return count;
    } on NativeEngineUnavailable catch (e) {
      // The isolate loads the engine too and reports a missing library as the
      // packaging fault it is, so this must not fail the search - but a build
      // that loads and is missing *this* symbol is worth a line, because on
      // Apple the lookup never fails and a stripped export would otherwise be
      // silent.
      LogService.warn('[ULC] CPU count unavailable, using a default: $e');
    }
    return 4;
  }

  /// Runs one segment search.
  ///
  /// Returns the raw status and, on success, the whole key with this segment
  /// filled in - returned rather than written into a list from the payload,
  /// because a `Uint8List` crosses an isolate boundary as a copy and the
  /// caller's own list is not the one this would write to.
  static _SegmentFound _searchInIsolate(_UlcPayload p) {
    final library = openUlcbruteNativeLibrary();
    final search = lookupNativeFunction(
      () => library.lookupFunction<_SegmentNative, _SegmentDart>(
        'qunleashed_ulc_recover_segment',
      ),
    );
    if (!_layoutMatches(library)) {
      return (status: _statusBadArgs, key: null);
    }

    final nonce = calloc<Uint8>(ulcNonceBytes);
    final baseKey = calloc<Uint8>(ulcKeyBytes);
    final outKey = calloc<Uint8>(ulcKeyBytes);
    try {
      nonce.asTypedList(ulcNonceBytes).setAll(0, p.nonce);
      baseKey.asTypedList(ulcKeyBytes).setAll(0, p.baseKey);
      final status = search(
        nonce,
        baseKey,
        p.segment,
        p.lfsr,
        p.threads,
        Pointer<NativeProgress>.fromAddress(p.channelAddress),
        outKey,
      );
      return (
        status: status,
        key: status == _statusOk
            ? Uint8List.fromList(outKey.asTypedList(ulcKeyBytes))
            : null,
      );
    } finally {
      calloc.free(nonce);
      calloc.free(baseKey);
      calloc.free(outKey);
    }
  }

  /// Whether the hand-written progress mirror agrees with the size the engine
  /// reports.
  ///
  /// This is the one hole the build cannot cover. `_Static_assert`s pin the C
  /// layout, but nothing protects a Dart `Struct`: add a field on one side only
  /// and Dart reads wrong offsets with no compile error and no link error.
  ///
  /// Here that means the bar reading `abort` as `permille` and Stop writing into
  /// `started` - so a four-minute search could not be stopped at all, which is
  /// the difference between a button and a page that has locked up.
  ///
  /// Checked in release too, deliberately. One FFI call once per isolate is
  /// cheap against handing a user a key that came out of the wrong offsets, and
  /// the key's destination is a card.
  ///
  /// Logged from the spawned isolate, which `spawnAttackIsolate` forwards to
  /// the calling one - so this reaches the sink and the console in a release
  /// build, where it is the only evidence of what went wrong.
  static bool _layoutMatches(DynamicLibrary library) {
    final native = lookupNativeFunction(
      () => library.lookupFunction<_Uint32Native, _Uint32Dart>(
        'qunleashed_ulc_progress_size',
      ),
    )();
    if (native == sizeOf<NativeProgress>()) return true;
    LogService.error(
      '[ULC] ABI mismatch, refusing to search: ulcbrute_progress is $native '
      'bytes natively and ${sizeOf<NativeProgress>()} in Dart',
    );
    return false;
  }

  /// The engine's own known-answer tests.
  ///
  /// Worth running once before the first recovery of a session: from here a
  /// packaging fault and a wrong answer arrive identically, as "nothing
  /// matched", and only this can tell them apart. Returns 0 when every check
  /// passed.
  ///
  /// [recover] runs it before its first search and caches the answer here: the
  /// tests are deterministic, so a second run of them can only say what the
  /// first did.

  static int selfTest() {
    try {
      return lookupNativeFunction(
        () => openUlcbruteNativeLibrary()
            .lookupFunction<_Int32Native, _Int32Dart>(
              'qunleashed_ulc_selftest',
            ),
      )();
    } on NativeEngineUnavailable catch (e) {
      LogService.warn('[ULC] self-test unavailable: $e');
      return -1000;
    }
  }
}

class _UlcPayload {
  const _UlcPayload({
    required this.nonce,
    required this.baseKey,
    required this.segment,
    required this.lfsr,
    required this.threads,
    required this.channelAddress,
  });

  final Uint8List nonce;
  final Uint8List baseKey;
  final int segment;
  final int lfsr;
  final int threads;

  /// An address rather than a pointer: a Pointer cannot be sent to an isolate,
  /// and the memory it names is process-scoped so the address is enough.
  ///
  /// This is the only thing the two isolates genuinely share, and it is why the
  /// progress bar can move while the search blocks.
  final int channelAddress;
}

/// What one segment search answers: the raw status, and the whole key with that
/// segment filled in when it found one.
typedef _SegmentFound = ({int status, Uint8List? key});
