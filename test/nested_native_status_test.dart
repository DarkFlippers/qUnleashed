// What the nested and static-encrypted engines' statuses mean to the run.
//
// #578: crapto1's lfsr_recovery32 returns NULL when it cannot allocate, and
// the bridges reported that as "no key" or "no candidates" - a failed attack
// that read like every other miss, and for static-encrypted a sector key with
// no candidates, whose nonces the user was told to collect again.
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/nested_models.dart';
import 'package:qunleashed/pages/tools/mifare/nested_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/static_encrypted_recoverer.dart';

/// Bit 47 set, so a key read back any narrower than 48 bits shows.
const _key = 0xA0A1A2A3A4A5;

const _first = NestedSample(nt: 0x01020304, ks: 0x05060708, par: null);
const _second = NestedSample(nt: 0x090A0B0C, ks: 0x0D0E0F10, par: null);

const _a = StaticNonce(
  cuid: 0x5BCBB2E4,
  sector: 3,
  isKeyA: true,
  nt: 0x11111111,
  ks: 0x22222222,
  par: 0x5,
);
const _b = StaticNonce(
  cuid: 0x5BCBB2E4,
  sector: 3,
  isKeyA: false,
  nt: 0x33333333,
  ks: 0x44444444,
  par: 0xA,
);

Matcher _allocationFailure(String fragment) => throwsA(
  isA<StateError>().having(
    (e) => e.message,
    'message',
    allOf(contains('could not allocate'), contains(fragment)),
  ),
);

void main() {
  group('nestedKeyWith', () {
    List<int>? handed;
    BigInt? crackWith(int found) => nestedKeyWith(
      (uid, nt0, ks0, nt1, ks1, hasSecond, out) {
        handed = [uid, nt0, ks0, nt1, ks1, hasSecond];
        out.value = found;
        return _key;
      },
      0x9DAEF650,
      _first,
      _second,
    );

    test('hands the engine both samples, in order', () {
      crackWith(1);

      expect(handed, [
        0x9DAEF650,
        0x01020304,
        0x05060708,
        0x090A0B0C,
        0x0D0E0F10,
        1,
      ]);
    });

    test('reads found 1 as the key', () {
      expect(crackWith(1), BigInt.from(_key));
    });

    test('reads found 0 as no key, whatever the key', () {
      expect(crackWith(0), isNull);
    });

    test('reads found -1 as a failed attack, not as no key', () {
      expect(() => crackWith(-1), _allocationFailure('nested'));
    });

    test('reads a found it has no meaning for as a failure, not as a key', () {
      expect(
        () => crackWith(2),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('found=2'),
          ),
        ),
      );
    });
  });

  group('nativeSolvers', () {
    test('a pair whose enumeration failed throws, not an empty list', () {
      using((arena) {
        final solve = nativeSolvers(
          arena,
          reduce: (_, _, _, _, _, _, _, _, _, countA, _, _, countB, _) {
            // Counts a pair that failed must not be read: written anyway, so
            // a status ignored shows as lists rather than as nothing.
            countA.value = 1;
            countB.value = 1;
            return -1;
          },
          single: (_, _, _, _, _, _) => 0,
        );

        expect(
          () => solve.pair(_a.cuid, _a, _b),
          _allocationFailure('reduce_pair returned -1'),
        );
      });
    });

    test('a pair that enumerated reads back both lists and the flag', () {
      using((arena) {
        List<int>? handed;
        final solve = nativeSolvers(
          arena,
          capacity: 4,
          reduce:
              (
                uid,
                ntA,
                ksA,
                parA,
                ntB,
                ksB,
                parB,
                outA,
                capA,
                countA,
                outB,
                capB,
                countB,
                truncated,
              ) {
                handed = [uid, ntA, ksA, parA, ntB, ksB, parB, capA, capB];
                outA[0] = _key;
                outB[0] = 1;
                outB[1] = 2;
                countA.value = 1;
                countB.value = 2;
                truncated.value = 1;
                return 0;
              },
          single: (_, _, _, _, _, _) => 0,
        );

        final solved = solve.pair(_a.cuid, _a, _b);

        expect(handed, [
          _a.cuid,
          _a.nt, _a.ks, _a.par, //
          _b.nt, _b.ks, _b.par,
          4, 4,
        ]);
        expect(solved.keyA, [_key]);
        expect(solved.keyB, [1, 2]);
        expect(solved.atCapacity, isTrue);
      });
    });

    test('a lone key whose enumeration failed throws, not no candidates', () {
      using((arena) {
        final solve = nativeSolvers(
          arena,
          reduce: (_, _, _, _, _, _, _, _, _, _, _, _, _, _) => 0,
          single: (_, _, _, _, _, _) => -1,
        );

        expect(
          () => solve.one(_a.cuid, _a),
          _allocationFailure('static_candidates returned -1'),
        );
      });
    });

    test('a lone key reads back its candidates, and a full buffer', () {
      using((arena) {
        var count = 2;
        List<int>? handed;
        final solve = nativeSolvers(
          arena,
          capacity: 2,
          reduce: (_, _, _, _, _, _, _, _, _, _, _, _, _, _) => 0,
          single: (uid, nt, ks, par, out, cap) {
            handed = [uid, nt, ks, par, cap];
            out[0] = _key;
            out[1] = 7;
            return count;
          },
        );

        final full = solve.one(_a.cuid, _a);
        expect(handed, [_a.cuid, _a.nt, _a.ks, _a.par, 2]);
        expect(full.keys, [_key, 7]);
        expect(full.atCapacity, isTrue);

        count = 1;
        final partial = solve.one(_a.cuid, _a);
        expect(partial.keys, [_key]);
        expect(partial.atCapacity, isFalse);
      });
    });

    test('a count past the buffer throws rather than reading past it', () {
      using((arena) {
        final solve = nativeSolvers(
          arena,
          capacity: 2,
          reduce: (_, _, _, _, _, _, _, _, _, _, _, _, _, _) => 0,
          // -1 as it arrives through a Uint32 return.
          single: (_, _, _, _, _, _) => 0xFFFFFFFF,
        );

        expect(
          () => solve.one(_a.cuid, _a),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('returned 4294967295 for a buffer of 2'),
            ),
          ),
        );
      });
    });
  });
}
