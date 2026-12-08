import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../../../services/native.dart';
import 'mfkey32_models.dart';

/// What one crack of a reader attempt found.
///
/// [key] when a partner was made with the attempt's key. Otherwise
/// [ambiguous] says whether a pair it tried fit more than one key, which is
/// reported as no key - see `unique_key` in mfkey32_bridge.c - but is worth a
/// line where a plain miss is not.
typedef PairResult = ({BigInt? key, bool ambiguous});

abstract class MfKey32Recoverer {
  /// The key [attempt] was made with, if one of [partners] was made with it
  /// too - found by trying them in order, stopping at the first.
  ///
  /// A pair more than one key fits is passed over, and the next tried. One
  /// crack however many partners there are: recovering the attempt's candidate
  /// keys is the expensive part, and it is done once.
  Future<PairResult> pairKey(
    int uid,
    ReaderAttempt attempt,
    List<ReaderAttempt> partners,
  );
}

typedef _PairNative = Int32 Function(
  Uint32 uid,
  Uint32 nt,
  Uint32 nr,
  Uint32 ar,
  Pointer<Uint32> partners,
  Uint32 count,
  Pointer<Uint64> key,
);

/// `qunleashed_mfkey32_recover_paired` as Dart calls it - and as a test that
/// stands in for the engine has to look.
typedef RecoverPairedCall = int Function(
  int uid,
  int nt,
  int nr,
  int ar,
  Pointer<Uint32> partners,
  int count,
  Pointer<Uint64> key,
);

// Its return codes besides a partner's index, as mfkey32_bridge.c names them.
const _pairedNone = -1; // PAIRED_NONE
const _pairedNoCandidates = -2; // PAIRED_NO_CANDIDATES
const _pairedAmbiguous = -3; // PAIRED_AMBIGUOUS

typedef _PairPayload = ({
  int uid,
  ReaderAttempt attempt,
  List<ReaderAttempt> partners,
});

class NativeMfKey32Recoverer implements MfKey32Recoverer {
  NativeMfKey32Recoverer();

  @override
  Future<PairResult> pairKey(
    int uid,
    ReaderAttempt attempt,
    List<ReaderAttempt> partners,
  ) async {
    if (partners.isEmpty) return (key: null, ambiguous: false);
    return spawnAttackIsolate(_pairInIsolate, (
      uid: uid,
      attempt: attempt,
      partners: partners,
    ));
  }

  static PairResult _pairInIsolate(_PairPayload p) =>
      pairWith(_loadPair(), p.uid, p.attempt, p.partners);

  static RecoverPairedCall _loadPair() {
    return lookupNativeFunction(
      () => openMifareNativeLibrary()
          .lookupFunction<_PairNative, RecoverPairedCall>(
            'qunleashed_mfkey32_recover_paired',
          ),
    );
  }
}

/// One call to `qunleashed_mfkey32_recover_paired` through [recoverPaired]:
/// [partners] packed as the (nt, nr, ar) triples it reads, and its return code
/// turned into a [PairResult] or a throw.
///
/// Apart from the isolate and the library lookup so that a test can stand in
/// for the engine. Nothing else exercises the packing or the codes, and a slip
/// in either reads as every sector having no key.
@visibleForTesting
PairResult pairWith(
  RecoverPairedCall recoverPaired,
  int uid,
  ReaderAttempt attempt,
  List<ReaderAttempt> partners,
) {
  assert(partners.isNotEmpty, 'pairKey returns before an empty list');
  return using((arena) {
    final packed = arena<Uint32>(3 * partners.length);
    final key = arena<Uint64>();
    for (final (i, (:nt, :nr, :ar)) in partners.indexed) {
      packed[3 * i] = nt;
      packed[3 * i + 1] = nr;
      packed[3 * i + 2] = ar;
    }
    final (:nt, :nr, :ar) = attempt;
    final code = recoverPaired(uid, nt, nr, ar, packed, partners.length, key);
    switch (code) {
      case >= 0:
        return (key: BigInt.from(key.value), ambiguous: false);
      case _pairedNone:
        return (key: null, ambiguous: false);
      case _pairedAmbiguous:
        // Said by the caller, which knows the sector and key it was for.
        return (key: null, ambiguous: true);
      case _pairedNoCandidates:
        // No candidate list: an attack that failed, not one that found
        // nothing - see `candidates_after_nonce` in mfkey32_bridge.c.
        throw StateError('mfkey32 could not allocate its candidate states');
      default:
        // A code the C side has and this build does not: the two disagree,
        // and "no key" would hide that.
        throw StateError(
          'qunleashed_mfkey32_recover_paired returned $code, '
          'which this build has no meaning for',
        );
    }
  });
}
