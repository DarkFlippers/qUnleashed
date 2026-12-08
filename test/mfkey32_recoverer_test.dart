import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_recoverer.dart';
import 'package:qunleashed/services/logging.dart';

import 'kept_lines.dart';

/// Stands in for `qunleashed_mfkey32_recover_paired`: records what it was
/// handed, reading the partners back the way the C does - `count` triples - and
/// answers [code], with [key] written whatever the code, so that a code read
/// as "no key" is seen to ignore it.
class FakeEngine {
  FakeEngine(this.code, {this.key = 0xA0A1A2A3A4A5});

  final int code;
  final int key;
  List<int>? attempt;
  List<int>? partners;

  int call(
    int uid,
    int nt,
    int nr,
    int ar,
    Pointer<Uint32> packed,
    int count,
    Pointer<Uint64> out,
  ) {
    attempt = [uid, nt, nr, ar];
    partners = packed.asTypedList(3 * count).toList();
    out.value = key;
    return code;
  }
}

/// Records the call [bruteforceKey] makes instead of spawning the engine.
class RecordingRecoverer extends NativeMfKey32Recoverer {
  (int, ReaderAttempt, List<ReaderAttempt>)? paired;

  @override
  Future<BigInt?> pairKey(
    int uid,
    ReaderAttempt attempt,
    List<ReaderAttempt> partners,
  ) async {
    paired = (uid, attempt, partners);
    return null;
  }
}

void main() {
  const uid = 0x9DAEF650;
  const attempt = (nt: 0x45EE5956, nr: 0x5DBDA898, ar: 0xC10FF355);
  const partners = [
    (nt: 0xCE55732A, nr: 0x9E5635A7, ar: 0x92E579EE),
    (nt: 0x01020304, nr: 0x05060708, ar: 0xFFFFFFFF),
  ];

  setUp(recordKeptLines);

  group('pairWith', () {
    test(
      'hands the engine the attempt, and the partners as triples in order',
      () {
        final engine = FakeEngine(-1);

        pairWith(engine.call, uid, attempt, partners);

        expect(engine.attempt, [uid, attempt.nt, attempt.nr, attempt.ar]);
        expect(engine.partners, [
          0xCE55732A, 0x9E5635A7, 0x92E579EE, //
          0x01020304, 0x05060708, 0xFFFFFFFF,
        ]);
      },
    );

    test('reads a partner index as the key, the first partner included', () {
      for (final index in [0, 1]) {
        expect(
          pairWith(FakeEngine(index).call, uid, attempt, partners),
          BigInt.from(0xA0A1A2A3A4A5),
          reason: 'index $index',
        );
      }
    });

    test('reads -1 as no key', () {
      expect(pairWith(FakeEngine(-1).call, uid, attempt, partners), isNull);
      expect(keptAbout('mfkey32'), isEmpty);
    });

    test('reads -3 as no key, and keeps a line naming the attempt', () {
      expect(pairWith(FakeEngine(-3).call, uid, attempt, partners), isNull);

      final lines = keptAbout('more than one key fits');
      expect(lines, isNotEmpty);
      expect(lines.single, contains('nt=45ee5956'));
      expect(keptLevelOf(lines.single), KeptLevel.caught);
    });

    test('reads -2 as a failed attack, not as no key', () {
      expect(
        () => pairWith(FakeEngine(-2).call, uid, attempt, partners),
        // The message, not only the type: an unknown code throws a StateError
        // too, and would pass for this one with its own case gone.
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('could not allocate'),
          ),
        ),
      );
    });

    test('reads a code this build does not know as a fault, not as no key', () {
      expect(
        () => pairWith(FakeEngine(-4).call, uid, attempt, partners),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', contains('-4')),
        ),
      );
    });
  });

  test('a line is its first attempt paired with its second alone', () async {
    final recoverer = RecordingRecoverer();
    const nonce = MfKey32Nonce(
      sectorName: '0',
      keyName: 'A',
      uid: uid,
      nt0: 1,
      nr0: 2,
      ar0: 3,
      nt1: 4,
      nr1: 5,
      ar1: 6,
    );

    await recoverer.bruteforceKey(nonce);

    // Field by field: a record holding a list compares the list by identity.
    final (pairedUid, first, others) = recoverer.paired!;
    expect(pairedUid, uid);
    expect(first, (nt: 1, nr: 2, ar: 3));
    expect(others, [(nt: 4, nr: 5, ar: 6)]);
  });

  test('an empty partner list is no key, without the engine', () async {
    expect(await NativeMfKey32Recoverer().pairKey(uid, attempt, []), isNull);
  });
}
