import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../../../services/logging.dart';
import '../../../services/native.dart';
import 'mfkey32_models.dart';

abstract class MfKey32Recoverer {
  /// The key both halves of [nonce] were made with - or null when they were
  /// not made with one key, or when more than one key fits both and nothing
  /// says which.
  Future<BigInt?> bruteforceKey(MfKey32Nonce nonce);

  /// The key [attempt] was made with, if one of [partners] was made with it
  /// too - found by trying them in order, stopping at the first.
  ///
  /// The same key [bruteforceKey] gives for the first pair, [attempt] as its
  /// first half and a partner as its second, that cracks - a pair more than
  /// one key fits is passed over - at the cost of one crack rather than one
  /// per partner.
  Future<BigInt?> pairKey(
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

  /// One native call for both: a line is an attempt with one partner.
  @override
  Future<BigInt?> bruteforceKey(MfKey32Nonce nonce) =>
      pairKey(nonce.uid, nonce.attempt0, [nonce.attempt1]);

  @override
  Future<BigInt?> pairKey(
    int uid,
    ReaderAttempt attempt,
    List<ReaderAttempt> partners,
  ) async {
    if (partners.isEmpty) return null;
    return spawnAttackIsolate(_pairInIsolate, (
      uid: uid,
      attempt: attempt,
      partners: partners,
    ));
  }

  static BigInt? _pairInIsolate(_PairPayload p) =>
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
/// turned into a key, no key, or a throw.
///
/// Apart from the isolate and the library lookup so that a test can stand in
/// for the engine. Nothing else exercises the packing or the codes, and a slip
/// in either reads as every sector having no key.
@visibleForTesting
BigInt? pairWith(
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
        return BigInt.from(key.value);
      case _pairedNone:
        return null;
      case _pairedAmbiguous:
        // More than one key fits, so none is reported - see `unique_key` in
        // mfkey32_bridge.c. Not a failure, and to the user the same as no key:
        // more attempts are what settles it either way. Kept so a report of a
        // key the reader surely used, and that never came, can be told apart
        // from one the attempts did not hold; the nonce says which attempt,
        // and keeps two such lines in a row from folding into one.
        final hex = nt.toRadixString(16).padLeft(8, '0');
        LogService.caught(
          '[Recover] mfkey32: more than one key fits reader attempt nt=$hex '
          'and a partner, so none was reported',
        );
        return null;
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
