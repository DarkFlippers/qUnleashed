import 'dart:ffi';

import 'package:ffi/ffi.dart';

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

typedef _PairDart = int Function(
  int uid,
  int nt,
  int nr,
  int ar,
  Pointer<Uint32> partners,
  int count,
  Pointer<Uint64> key,
);

typedef _PairPayload = ({
  int uid,
  ReaderAttempt attempt,
  List<ReaderAttempt> partners,
});

class NativeMfKey32Recoverer implements MfKey32Recoverer {
  NativeMfKey32Recoverer();

  /// The engine returned no candidate list: an attack that failed, not one
  /// that found nothing. Defensive - see `candidates_after_nonce` in
  /// mfkey32_bridge.c for why crapto1 as vendored does not get this far.
  static StateError _noCandidates() =>
      StateError('mfkey32 could not allocate its candidate states');

  /// More than one key fits, so none is reported - see `unique_key` in
  /// mfkey32_bridge.c. Not a failure, and to the user the same as no key: more
  /// attempts are what settles it either way. Kept so a report of a key the
  /// reader surely used, and that never came, can be told apart from one the
  /// attempts did not hold.
  static void _ambiguous() => LogService.caught(
    '[Recover] mfkey32: more than one key fits a pair of reader attempts, '
    'so none was reported',
  );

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

  static BigInt? _pairInIsolate(_PairPayload p) {
    final pair = _loadPair();
    return using((arena) {
      final partners = arena<Uint32>(3 * p.partners.length);
      final key = arena<Uint64>();
      for (final (i, (:nt, :nr, :ar)) in p.partners.indexed) {
        partners[3 * i] = nt;
        partners[3 * i + 1] = nr;
        partners[3 * i + 2] = ar;
      }
      final (:nt, :nr, :ar) = p.attempt;
      switch (pair(p.uid, nt, nr, ar, partners, p.partners.length, key)) {
        case >= 0:
          return BigInt.from(key.value);
        case -3:
          _ambiguous();
          return null;
        case -2:
          throw _noCandidates();
        default:
          return null;
      }
    });
  }

  static _PairDart _loadPair() {
    return lookupNativeFunction(
      () => openMifareNativeLibrary().lookupFunction<_PairNative, _PairDart>(
        'qunleashed_mfkey32_recover_paired',
      ),
    );
  }
}
