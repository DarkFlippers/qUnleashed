import 'dart:ffi';

import 'package:ffi/ffi.dart';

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
  /// The same key [bruteforceKey] gives for the first of those pairs that
  /// cracks, at the cost of one crack rather than one per partner.
  Future<BigInt?> pairKey(
    int uid,
    ReaderAttempt attempt,
    List<ReaderAttempt> partners,
  );
}

typedef _RecoverNative = Uint64 Function(
  Uint32 uid,
  Uint32 nt0,
  Uint32 nr0,
  Uint32 ar0,
  Uint32 nt1,
  Uint32 nr1,
  Uint32 ar1,
  Pointer<Int32> found,
);

typedef _RecoverDart = int Function(
  int uid,
  int nt0,
  int nr0,
  int ar0,
  int nt1,
  int nr1,
  int ar1,
  Pointer<Int32> found,
);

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

  /// The candidate list did not fit in memory: an attack that failed, not one
  /// that found nothing.
  static StateError _noCandidates() =>
      StateError('mfkey32 could not allocate its candidate states');

  @override
  Future<BigInt?> bruteforceKey(MfKey32Nonce nonce) {
    final payload = _RecoverPayload(
      nonce.uid,
      nonce.nt0,
      nonce.nr0,
      nonce.ar0,
      nonce.nt1,
      nonce.nr1,
      nonce.ar1,
    );
    return spawnAttackIsolate(_recoverInIsolate, payload);
  }

  @override
  Future<BigInt?> pairKey(
    int uid,
    ReaderAttempt attempt,
    List<ReaderAttempt> partners,
  ) => spawnAttackIsolate(_pairInIsolate, (
    uid: uid,
    attempt: attempt,
    partners: partners,
  ));

  static BigInt? _recoverInIsolate(_RecoverPayload p) {
    final recover = _loadRecover();
    final found = calloc<Int32>();
    try {
      final key = recover(
        p.uid,
        p.nt0,
        p.nr0,
        p.ar0,
        p.nt1,
        p.nr1,
        p.ar1,
        found,
      );
      if (found.value < 0) throw _noCandidates();
      if (found.value == 0) return null;
      return BigInt.from(key);
    } finally {
      calloc.free(found);
    }
  }

  static BigInt? _pairInIsolate(_PairPayload p) {
    final pair = _loadPair();
    if (p.partners.isEmpty) return null;
    final partners = calloc<Uint32>(3 * p.partners.length);
    final key = calloc<Uint64>();
    try {
      for (final (i, (:nt, :nr, :ar)) in p.partners.indexed) {
        partners[3 * i] = nt;
        partners[3 * i + 1] = nr;
        partners[3 * i + 2] = ar;
      }
      final (:nt, :nr, :ar) = p.attempt;
      final found = pair(p.uid, nt, nr, ar, partners, p.partners.length, key);
      if (found == -2) throw _noCandidates();
      if (found < 0) return null;
      return BigInt.from(key.value);
    } finally {
      calloc.free(partners);
      calloc.free(key);
    }
  }

  static _RecoverDart _loadRecover() {
    return lookupNativeFunction(
      () => openMifareNativeLibrary()
          .lookupFunction<_RecoverNative, _RecoverDart>(
            'qunleashed_mfkey32_recover_key',
          ),
    );
  }

  static _PairDart _loadPair() {
    return lookupNativeFunction(
      () => openMifareNativeLibrary().lookupFunction<_PairNative, _PairDart>(
        'qunleashed_mfkey32_recover_paired',
      ),
    );
  }
}

class _RecoverPayload {
  const _RecoverPayload(
    this.uid,
    this.nt0,
    this.nr0,
    this.ar0,
    this.nt1,
    this.nr1,
    this.ar1,
  );

  final int uid;
  final int nt0;
  final int nr0;
  final int ar0;
  final int nt1;
  final int nr1;
  final int ar1;
}
