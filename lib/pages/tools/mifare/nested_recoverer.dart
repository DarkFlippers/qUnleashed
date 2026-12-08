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
  ///
  /// Throws when the attack could not run - the engine could not allocate its
  /// candidate states, say - which is a failed attack and not a miss (#578).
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
    return spawnAttackIsolate(
      _recoverInIsolate,
      _RecoverPayload(nonce.cuid, nonce.samples[0], nonce.samples[1]),
    );
  }

  static BigInt? _recoverInIsolate(_RecoverPayload p) => nestedKeyWith(
    lookupNativeFunction(
      () => openMifareNativeLibrary()
          .lookupFunction<_RecoverNative, NestedRecoverCall>(
            'qunleashed_nested_recover_key',
          ),
    ),
    p.uid,
    p.first,
    p.second,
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
  NestedSample first,
  NestedSample second,
) => using((arena) {
  final found = arena<Int32>();
  final key = recover(uid, first.nt, first.ks, second.nt, second.ks, 1, found);
  return switch (found.value) {
    1 => BigInt.from(key),
    0 => null,
    // No candidate list: an attack that failed, not one that found nothing
    // (#578).
    -1 => throw StateError('nested could not allocate its candidate states'),
    final other => throw StateError(
      'qunleashed_nested_recover_key set found=$other, which this build has '
      'no meaning for',
    ),
  };
});

class _RecoverPayload {
  const _RecoverPayload(this.uid, this.first, this.second);

  final int uid;
  final NestedSample first;
  final NestedSample second;
}
