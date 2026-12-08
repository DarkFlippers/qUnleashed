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

  /// The engine returned no candidate list: an attack that failed, not one
  /// that found nothing.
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
      switch (found.value) {
        case 1:
          return BigInt.from(key);
        case 2:
          _ambiguous();
          return null;
        case < 0:
          throw _noCandidates();
        default:
          return null;
      }
    } finally {
      calloc.free(found);
    }
  }

  static BigInt? _pairInIsolate(_PairPayload p) {
    final pair = _loadPair();
    if (p.partners.isEmpty) return null;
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
