import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_recoverer.dart';

/// Stands in for `qunleashed_mfkey32_recover_paired`: records what it was
/// handed, reading the partners back the way the C does - `count` triples - and
/// answers [code], with [key] written whatever the code, so that a code read
/// as "no key" is seen to ignore it.
class FakeEngine {
  FakeEngine(this.code);

  /// Bit 47 set, so a key read back any narrower than 48 bits shows.
  static const key = 0xA0A1A2A3A4A5;

  final int code;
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

void main() {
  const uid = 0x9DAEF650;
  const attempt = (nt: 0x45EE5956, nr: 0x5DBDA898, ar: 0xC10FF355);
  const partners = [
    (nt: 0xCE55732A, nr: 0x9E5635A7, ar: 0x92E579EE),
    (nt: 0x01020304, nr: 0x05060708, ar: 0xFFFFFFFF),
  ];

  group('pairWith', () {
    PairResult crackWith(int code) =>
        pairWith(FakeEngine(code).call, uid, attempt, partners);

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
          crackWith(index),
          (key: BigInt.from(FakeEngine.key), ambiguous: false),
          reason: 'index $index',
        );
      }
    });

    test('reads -1 as no key', () {
      expect(crackWith(-1), (key: null, ambiguous: false));
    });

    test('reads -3 as no key, because more than one fits', () {
      expect(crackWith(-3), (key: null, ambiguous: true));
    });

    test('reads -2 as a failed attack, not as no key', () {
      expect(
        () => crackWith(-2),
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
        () => crackWith(-4),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', contains('-4')),
        ),
      );
    });
  });

  test('an empty partner list is no key, without the engine', () async {
    expect(await NativeMfKey32Recoverer().pairKey(uid, attempt, []), (
      key: null,
      ambiguous: false,
    ));
  });
}
