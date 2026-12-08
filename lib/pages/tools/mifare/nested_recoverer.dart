import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../../../services/native.dart';
import 'nested_models.dart';

abstract class NestedRecoverer {
  /// Recovers the sector key for a nested [nonce], or null if none was found.
  ///
  /// Only the two-sample (weak nested) case is uniquely recoverable on its own;
  /// single-sample static-encrypted nonces return null here.
  Future<BigInt?> recoverKey(NestedNonce nonce);
}

typedef _RecoverNative = Uint64 Function(
  Uint32 uid,
  Uint32 nt0,
  Uint32 ks0,
  Uint32 nt1,
  Uint32 ks1,
  Int32 hasSecond,
  Pointer<Int32> found,
);

/// `qunleashed_nested_recover_key` as Dart calls it - and as a test that
/// stands in for the engine has to look.
typedef NestedRecoverCall = int Function(
  int uid,
  int nt0,
  int ks0,
  int nt1,
  int ks1,
  int hasSecond,
  Pointer<Int32> found,
);

class NativeNestedRecoverer implements NestedRecoverer {
  NativeNestedRecoverer();

  @override
  Future<BigInt?> recoverKey(NestedNonce nonce) {
    if (!nonce.hasPair) return Future.value(null);
    final first = nonce.samples[0];
    final second = nonce.samples[1];
    final payload = _RecoverPayload(
      nonce.cuid,
      first.nt,
      first.ks,
      second.nt,
      second.ks,
    );
    return spawnAttackIsolate(_recoverInIsolate, payload);
  }

  static BigInt? _recoverInIsolate(_RecoverPayload p) => nestedKeyWith(
    lookupNativeFunction(
      () => openMifareNativeLibrary()
          .lookupFunction<_RecoverNative, NestedRecoverCall>(
            'qunleashed_nested_recover_key',
          ),
    ),
    p.uid,
    (nt: p.nt0, ks: p.ks0),
    (nt: p.nt1, ks: p.ks1),
  );
}

/// One call to `qunleashed_nested_recover_key` through [recover], with both
/// samples, its `found` flag turned into a key, no key, or a throw.
///
/// Apart from the isolate and the library lookup so that a test can stand in
/// for the engine: a failed attack read as "no key" looks like every other
/// miss.
@visibleForTesting
BigInt? nestedKeyWith(
  NestedRecoverCall recover,
  int uid,
  ({int nt, int ks}) first,
  ({int nt, int ks}) second,
) => using((arena) {
  final found = arena<Int32>();
  final key = recover(uid, first.nt, first.ks, second.nt, second.ks, 1, found);
  return switch (found.value) {
    0 => null,
    // No candidate list: an attack that failed, not one that found nothing
    // (#578).
    < 0 => throw StateError('nested could not allocate its candidate states'),
    _ => BigInt.from(key),
  };
});

class _RecoverPayload {
  const _RecoverPayload(this.uid, this.nt0, this.ks0, this.nt1, this.ks1);

  final int uid;
  final int nt0;
  final int ks0;
  final int nt1;
  final int ks1;
}
