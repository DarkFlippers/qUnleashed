import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../../../services/native.dart';
import 'nested_models.dart';

abstract class NestedRecoverer {
  /// Every key that fits both samples of a nested [nonce], or none.
  ///
  /// Usually one. More is not a fault: two samples do not always pin the key,
  /// and answering with the first that fitted lost the real one. The caller
  /// puts all of them in the dictionary, where the Flipper tries each on the
  /// card - see `nested_bridge.c`.
  ///
  /// Only the two-sample (weak nested) case is recoverable on its own;
  /// single-sample static-encrypted nonces return none here.
  ///
  /// Throws when the attack could not run - the engine could not allocate its
  /// candidate states, say - which is a failed attack and not a miss (#578).
  Future<List<BigInt>> recoverKeys(NestedNonce nonce);
}

typedef _RecoverNative = Int32 Function(
  Uint32 uid,
  Uint32 nt0,
  Uint32 ks0,
  Uint32 nt1,
  Uint32 ks1,
  Pointer<Uint64> keys,
  Uint32 capacity,
);

/// `qunleashed_nested_recover_keys` as Dart calls it - and as a test that
/// stands in for the engine has to look.
typedef NestedRecoverCall = int Function(
  int uid,
  int nt0,
  int ks0,
  int nt1,
  int ks1,
  Pointer<Uint64> keys,
  int capacity,
);

class NativeNestedRecoverer implements NestedRecoverer {
  NativeNestedRecoverer();

  @override
  Future<List<BigInt>> recoverKeys(NestedNonce nonce) {
    if (!nonce.hasPair) return Future.value(const []);
    return spawnAttackIsolate(_recoverInIsolate, nonce);
  }

  static List<BigInt> _recoverInIsolate(NestedNonce n) => nestedKeysWith(
    lookupNativeFunction(
      () => openMifareNativeLibrary()
          .lookupFunction<_RecoverNative, NestedRecoverCall>(
            'qunleashed_nested_recover_keys',
          ),
    ),
    n.cuid,
    n.samples[0],
    n.samples[1],
  );
}

/// Room for the keys of one call: the usual answer is one, and the second case
/// in `lib/modules/cpp/mfkey32/test/nested_kat.c` has 32. More are read with a
/// second call.
@visibleForTesting
const nestedKeysRoom = 64;

/// `qunleashed_nested_recover_keys` through [recover], with both samples: the
/// keys that fit, none, or a throw.
///
/// Apart from the isolate and the library lookup so that a test can stand in
/// for the engine: a failed attack read as "no key" looks like every other
/// miss.
@visibleForTesting
List<BigInt> nestedKeysWith(
  NestedRecoverCall recover,
  int uid,
  NestedSample first,
  NestedSample second,
) => using((arena) {
  int ask(Pointer<Uint64> keys, int room) => switch (recover(
    uid,
    first.nt,
    first.ks,
    second.nt,
    second.ks,
    keys,
    room,
  )) {
    // No candidate list: an attack that failed, not one that found nothing
    // (#578).
    -1 => throw StateError('nested could not allocate its candidate states'),
    final count when count < 0 => throw StateError(
      'qunleashed_nested_recover_keys returned $count, which this build '
      'has no meaning for',
    ),
    final count => count,
  };

  var keys = arena<Uint64>(nestedKeysRoom);
  final count = ask(keys, nestedKeysRoom);
  if (count > nestedKeysRoom) {
    // The same samples give the same keys, so this time there is room for all.
    keys = arena<Uint64>(count);
    final again = ask(keys, count);
    if (again != count) {
      throw StateError(
        'qunleashed_nested_recover_keys found $count keys, then $again',
      );
    }
  }
  return [for (var i = 0; i < count; i++) BigInt.from(keys[i])];
});
