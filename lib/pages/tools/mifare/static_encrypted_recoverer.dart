import 'dart:collection';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../../../services/logging.dart';
import '../../../services/native.dart';
import 'cuid_dict_format.dart';
import 'nested_models.dart';

/// Per-CUID candidate dictionary produced for the static-encrypted /
/// single-nonce path. A single nonce under-constrains the key (tens of
/// thousands of candidates), so these must be verified against the tag on the
/// device.
///
/// [body] is assembled inside the worker isolate so that formatting millions of
/// entries never runs on the UI isolate, and it carries the gaps that would
/// leave part of the card unattacked — see [CuidDictBody]. It is null when this
/// one card failed, in which case [error] says why; the other cards in the same
/// run still get their dictionaries.
class StaticCandidateDict {
  const StaticCandidateDict.built(this.cuid, CuidDictBody this.body)
    : error = null;

  const StaticCandidateDict.failed(this.cuid, Object this.error) : body = null;

  final int cuid;
  final CuidDictBody? body;
  final Object? error;
}

/// One card's nonce for a single (sector, key type), flattened to the scalars
/// the attack needs.
class StaticNonce {
  const StaticNonce({
    required this.cuid,
    required this.sector,
    required this.isKeyA,
    required this.nt,
    required this.ks,
    required this.par,
  });

  final int cuid;
  final int sector;
  final bool isKeyA;
  final int nt;
  final int ks;
  final int par;
}

/// A batch of candidates for one sector key. [atCapacity] means the generator
/// hit its output limit, so the real key may not be among [keys].
typedef CandidateBatch = ({Uint64List keys, bool atCapacity});

/// Both of a sector's candidate batches, labelled by key type so the two can
/// never be filed under each other's key index.
typedef CandidatePair = ({Uint64List keyA, Uint64List keyB, bool atCapacity});

/// Candidates for a sector that exposes both keys.
typedef PairSolver = CandidatePair Function(
  int cuid,
  StaticNonce a,
  StaticNonce b,
);

/// Candidates for a lone key.
typedef LoneSolver = CandidateBatch Function(int cuid, StaticNonce one);

abstract class StaticEncryptedRecoverer {
  /// Builds per-CUID candidate dictionaries from single-sample nonces. Sectors
  /// that expose both key A and key B are seednt-cross-filtered (FM11RF08S);
  /// lone keys fall back to the parity-filtered candidate set.
  Future<List<StaticCandidateDict>> buildCandidateDicts(
    List<NestedNonce> nonces,
  );
}

/// Groups [singles] by card and sector key and assembles one dictionary per
/// card, asking [solvePair] for a sector that exposes both keys and [solveOne]
/// for a lone key.
///
/// Candidate generation is injected, so the part that decides which key index
/// each candidate is filed under can be exercised without the native engine.
/// Either callback may return a view over a buffer it reuses on the next call:
/// each batch is consumed before the next is requested.
///
/// A card whose generation throws yields a [StaticCandidateDict] carrying the
/// error instead of a body, so one bad card costs one card. The error is
/// logged here, with its stack: the row it becomes says only that the card
/// failed.
List<StaticCandidateDict> buildStaticDicts(
  List<StaticNonce> singles, {
  required PairSolver solvePair,
  required LoneSolver solveOne,
}) {
  // cuid -> sector -> {isKeyA -> nonce}. Sectors are held in ascending order so
  // the file reads the way the firmware walks its key indices
  // (`current_key_idx++`, sector = index / 2). It rewinds and filters on the
  // index at every step, so that buys a deterministic file, not correctness.
  final grouped = <int, SplayTreeMap<int, Map<bool, StaticNonce>>>{};
  for (final s in singles) {
    grouped
            .putIfAbsent(s.cuid, SplayTreeMap.new)
            .putIfAbsent(s.sector, () => {})[s.isKeyA] =
        s;
  }

  final results = <StaticCandidateDict>[];
  grouped.forEach((cuid, sectors) {
    final builder = CuidDictBuilder();
    void emit(StaticNonce nonce, Uint64List keys, {required bool atCapacity}) =>
        builder.add(
          sector: nonce.sector,
          isKeyA: nonce.isKeyA,
          keys: keys,
          atCapacity: atCapacity,
        );

    try {
      for (final bySide in sectors.values) {
        final a = bySide[true];
        final b = bySide[false];
        if (a != null && b != null) {
          final solved = solvePair(cuid, a, b);
          // A truncated enumeration on either key poisons the other's
          // cross-filter, so the flag applies to both.
          emit(a, solved.keyA, atCapacity: solved.atCapacity);
          emit(b, solved.keyB, atCapacity: solved.atCapacity);
        } else {
          final one = a ?? b!;
          final solved = solveOne(cuid, one);
          emit(one, solved.keys, atCapacity: solved.atCapacity);
        }
      }
      results.add(StaticCandidateDict.built(cuid, builder.build()));
    } catch (e, st) {
      // No card id: no kept line names one of the user's cards.
      LogService.error(
        '[Recover] static candidates failed for a card: '
        '${LogService.describe(e, st)}',
      );
      results.add(StaticCandidateDict.failed(cuid, e));
    }
  });
  return results;
}

// Raw candidate buffers are sized well above the ~135k a single nonce was
// observed to yield (135075, for a 32-bit keystream via lfsr_recovery32). The
// cap is a defensive bound on an empirical maximum, not an expected outcome —
// reaching it is what `atCapacity` reports.
const _capacity = 1 << 18;

typedef _StaticNative = Int32 Function(
  Uint32,
  Uint32,
  Uint32,
  Uint32,
  Pointer<Uint64>,
  Uint32,
);

/// `qunleashed_static_candidates` as Dart calls it - and as a test that stands
/// in for the engine has to look.
typedef StaticCandidatesCall = int Function(
  int uid,
  int nt,
  int ks,
  int par,
  Pointer<Uint64> out,
  int cap,
);

typedef _ReduceNative = Int32 Function(
  Uint32,
  Uint32,
  Uint32,
  Uint32,
  Uint32,
  Uint32,
  Uint32,
  Pointer<Uint64>,
  Uint32,
  Pointer<Uint32>,
  Pointer<Uint64>,
  Uint32,
  Pointer<Uint32>,
  Pointer<Uint32>,
);

/// `qunleashed_rf08s_reduce_pair` as Dart calls it - and as a test that stands
/// in for the engine has to look.
typedef ReducePairCall = int Function(
  int uid,
  int ntA,
  int ksA,
  int parA,
  int ntB,
  int ksB,
  int parB,
  Pointer<Uint64> outA,
  int capA,
  Pointer<Uint32> countA,
  Pointer<Uint64> outB,
  int capB,
  Pointer<Uint32> countB,
  Pointer<Uint32> truncated,
);

class NativeStaticEncryptedRecoverer implements StaticEncryptedRecoverer {
  @override
  Future<List<StaticCandidateDict>> buildCandidateDicts(
    List<NestedNonce> nonces,
  ) {
    final singles = nonces
        .where((n) => !n.hasPair)
        .map(
          (n) => StaticNonce(
            cuid: n.cuid,
            sector: n.sector,
            isKeyA: n.keyType == NestedKeyType.a,
            nt: n.samples[0].nt,
            ks: n.samples[0].ks,
            // The parser drops a lone sample without parity, so this holds for
            // every nonce that reaches here.
            par: n.par!,
          ),
        )
        .toList(growable: false);
    if (singles.isEmpty) return Future.value(const []);
    // Isolate.run hands the result back by ownership transfer rather than
    // copying it, so the assembled bodies cross the boundary for free — a
    // plain SendPort would deep-copy every byte of them.
    return spawnAttackIsolate(_buildInIsolate, singles);
  }

  static List<StaticCandidateDict> _buildInIsolate(List<StaticNonce> singles) {
    final library = openMifareNativeLibrary();
    final staticFn = lookupNativeFunction(
      () => library.lookupFunction<_StaticNative, StaticCandidatesCall>(
        'qunleashed_static_candidates',
      ),
    );
    final reduceFn = lookupNativeFunction(
      () => library.lookupFunction<_ReduceNative, ReducePairCall>(
        'qunleashed_rf08s_reduce_pair',
      ),
    );

    // The arena frees whatever was taken even if allocation fails part-way
    // through, and native memory is process-scoped: it outlives the isolate,
    // so leaking it here would survive the run.
    return using((arena) {
      final solve = nativeSolvers(arena, reduce: reduceFn, single: staticFn);
      return buildStaticDicts(
        singles,
        solvePair: solve.pair,
        solveOne: solve.one,
      );
    });
  }
}

/// The two native generators as the callbacks [buildStaticDicts] takes, over
/// buffers [arena] owns: each status turned into candidates or a throw.
///
/// Apart from the isolate and the library lookup so that a test can stand in
/// for the engine. A failed enumeration read as zero candidates reports a
/// sector key with no candidates, and tells the user to re-collect nonces that
/// were fine, instead of an attack that failed (#578).
///
/// Every list returned is a view over those buffers: valid only while [arena]
/// is, and overwritten by the next call to either solver.
@visibleForTesting
({PairSolver pair, LoneSolver one}) nativeSolvers(
  Arena arena, {
  required ReducePairCall reduce,
  required StaticCandidatesCall single,
  int capacity = _capacity,
}) {
  final bufA = arena<Uint64>(capacity);
  final bufB = arena<Uint64>(capacity);
  final cntA = arena<Uint32>();
  final cntB = arena<Uint32>();
  final trunc = arena<Uint32>();
  return (
    pair: (cuid, a, b) {
      final status = reduce(
        cuid,
        a.nt,
        a.ks,
        a.par,
        b.nt,
        b.ks,
        b.par,
        bufA,
        capacity,
        cntA,
        bufB,
        capacity,
        cntB,
        trunc,
      );
      if (status != 0) {
        throw StateError(
          'static-encrypted could not allocate its candidate states '
          '(qunleashed_rf08s_reduce_pair returned $status)',
        );
      }
      // The counts come back post-cross-filter, so they cannot reveal a
      // truncated enumeration; the native side reports that separately.
      return (
        keyA: bufA.asTypedList(cntA.value),
        keyB: bufB.asTypedList(cntB.value),
        atCapacity: trunc.value != 0,
      );
    },
    one: (cuid, one) {
      final n = single(cuid, one.nt, one.ks, one.par, bufA, capacity);
      if (n < 0) {
        throw StateError(
          'static-encrypted could not allocate its candidate states '
          '(qunleashed_static_candidates returned $n)',
        );
      }
      // No count the engine can return, and a view that long would run past
      // the buffer into memory nothing here owns. What it takes is the C
      // return type and this one drifting apart: -1 through a Uint32 arrives
      // as 4294967295.
      if (n > capacity) {
        throw StateError(
          'qunleashed_static_candidates returned $n for a buffer of $capacity',
        );
      }
      return (keys: bufA.asTypedList(n), atCapacity: n >= capacity);
    },
  );
}
