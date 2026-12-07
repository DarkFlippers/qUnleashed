import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/key_nonce_parser.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/nested_models.dart';
import 'package:qunleashed/pages/tools/mifare/recover_models.dart';
import 'package:qunleashed/pages/tools/mifare/recover_routing.dart';

/// Single-sample nested line (hardnested when [dist] is null, static-encrypted
/// when a [dist] is present — regardless of its value).
NestedNonce single({
  int cuid = 0x11111111,
  int sector = 0,
  NestedKeyType keyType = NestedKeyType.a,
  int? dist,
  int nt = 0x11223344,
}) => NestedNonce(
  sector: sector,
  keyType: keyType,
  cuid: cuid,
  dist: dist,
  samples: [NestedSample(nt: nt, ks: 0, par: 0)],
);

/// Two-sample nested line with distinct nonces (weak / static-nonce).
NestedNonce pair({
  int cuid = 0x22222222,
  int sector = 1,
  NestedKeyType keyType = NestedKeyType.a,
  int? dist,
}) => NestedNonce(
  sector: sector,
  keyType: keyType,
  cuid: cuid,
  dist: dist,
  samples: const [
    NestedSample(nt: 0xAAAAAAAA, ks: 0, par: 0),
    NestedSample(nt: 0xBBBBBBBB, ks: 0, par: 0),
  ],
);

MfKey32Nonce reader({
  int uid = 0x33333333,
  String sectorName = '0',
  String keyName = 'A',
  int nt0 = 0,
  int nr0 = 0,
  int ar0 = 0,
  int nt1 = 0,
  int nr1 = 0,
  int ar1 = 0,
}) => MfKey32Nonce(
  sectorName: sectorName,
  keyName: keyName,
  uid: uid,
  nt0: nt0,
  nr0: nr0,
  ar0: ar0,
  nt1: nt1,
  nr1: nr1,
  ar1: ar1,
);

void main() {
  group('splitSingles', () {
    test('a single carrying a dist routes to static-encrypted', () {
      final (statics, hard) = splitSingles([single(dist: 5)]);
      expect(statics, hasLength(1));
      expect(hard, isEmpty);
    });

    test('a single without a dist routes to hardnested', () {
      final (statics, hard) = splitSingles([single(dist: null)]);
      expect(statics, isEmpty);
      expect(hard, hasLength(1));
      expect(hard.single, hasLength(1));
    });

    // The taxonomy pivots on dist *presence*, not its value: dist == 0 is a
    // static-encrypted FM11RF08S line, not a hardnested one. (Regression guard:
    // this was previously mis-routed.)
    test('dist == 0 is static-encrypted, not hardnested', () {
      final (statics, hard) = splitSingles([single(dist: 0)]);
      expect(statics, hasLength(1));
      expect(hard, isEmpty);
    });

    test('hardnested singles group by (cuid, sector, key)', () {
      final (statics, hard) = splitSingles([
        single(cuid: 1, sector: 3, keyType: NestedKeyType.a),
        single(cuid: 1, sector: 3, keyType: NestedKeyType.a),
        single(cuid: 1, sector: 3, keyType: NestedKeyType.b),
        single(cuid: 2, sector: 3, keyType: NestedKeyType.a),
      ]);
      expect(statics, isEmpty);
      // (1,3,A) has two nonces; (1,3,B) and (2,3,A) one each.
      expect(hard.map((g) => g.length).toList()..sort(), [1, 1, 2]);
    });

    test('mixed singles split into their two buckets', () {
      final (statics, hard) = splitSingles([
        single(dist: 7),
        single(dist: null, sector: 4),
        single(dist: 0),
      ]);
      expect(statics, hasLength(2));
      expect(hard, hasLength(1));
    });

    test('empty input yields empty buckets', () {
      final (statics, hard) = splitSingles(const []);
      expect(statics, isEmpty);
      expect(hard, isEmpty);
    });
  });

  group('weakKind', () {
    test('dist == 0 is a static nonce', () {
      expect(weakKind(pair(dist: 0)), RecoverKind.staticNonce);
    });

    test('a nonzero dist is a weak PRNG', () {
      expect(weakKind(pair(dist: 42)), RecoverKind.weakNested);
    });

    test('a missing dist defaults to weak nested', () {
      expect(weakKind(pair(dist: null)), RecoverKind.weakNested);
    });
  });

  // A reader's lines for one sector key are not copies of one answer: every
  // authentication draws a fresh nonce, and a reader may use several keys on
  // one sector. Only a line repeated nonce for nonce adds nothing.
  group('groupReaderNonces', () {
    test('keeps two lines for one sector key when their nonces differ', () {
      final k1 = reader(nt0: 0x11, nr0: 0x12, ar0: 0x13);
      final k2 = reader(nt0: 0x21, nr0: 0x22, ar0: 0x23);

      expect(groupReaderNonces([k1, k2]), [
        [k1, k2],
      ]);
    });

    test('collapses an exact repeat to the first copy', () {
      final first = reader(nt0: 0x11, nr1: 0x12);
      final result = groupReaderNonces([first, reader(nt0: 0x11, nr1: 0x12)]);

      expect(result, hasLength(1));
      expect(result.single, hasLength(1));
      expect(identical(result.single.single, first), isTrue);
    });

    // All six values are the line's identity. Drop any one from the dedupe key
    // and the two lines that differ only there collapse into one - which is a
    // line lost, and with it any key only that line could give.
    for (final (field, other) in <(String, MfKey32Nonce)>[
      ('nt0', reader(nt0: 1)),
      ('nr0', reader(nr0: 1)),
      ('ar0', reader(ar0: 1)),
      ('nt1', reader(nt1: 1)),
      ('nr1', reader(nr1: 1)),
      ('ar1', reader(ar1: 1)),
    ]) {
      test('a line that differs only in $field is not a repeat', () {
        expect(groupReaderNonces([reader(), other]).single, hasLength(2));
      });
    }

    test('groups by card, sector and key type, in order of first sight', () {
      final s2a = reader(uid: 9, sectorName: '2', keyName: 'A');
      final s2b = reader(uid: 9, sectorName: '2', keyName: 'B');
      final s3a = reader(uid: 9, sectorName: '3', keyName: 'A');
      final otherCard = reader(uid: 8, sectorName: '2', keyName: 'A');
      final s2aAgain = reader(uid: 9, sectorName: '2', keyName: 'A', nt0: 1);

      expect(groupReaderNonces([s2a, s2b, s3a, otherCard, s2aAgain]), [
        [s2a, s2aAgain],
        [s2b],
        [s3a],
        [otherCard],
      ]);
    });

    // The sample line KeyNonceParser documents, in the firmware's format, as
    // the parser reads it.
    test('a real log line read twice is one line', () {
      const line =
          'Sec 2 key A cuid 2a234f80 nt0 55721809 nr0 ce9985f6 ar0 772f55be '
          'nt1 a27173f2 nr1 e386b505 ar1 5fa65203';
      final result = groupReaderNonces(KeyNonceParser.parse('$line\n$line\n'));

      expect(result, hasLength(1));
      final only = result.single.single;
      expect((only.uid, only.sectorName, only.keyName), (0x2a234f80, '2', 'a'));
      expect(only.ar1, 0x5fa65203);
    });
  });

  group('dedupeNestedNonces', () {
    test('collapses duplicate cuid/sector/key', () {
      final result = dedupeNestedNonces([
        pair(cuid: 5, sector: 1, keyType: NestedKeyType.a),
        pair(cuid: 5, sector: 1, keyType: NestedKeyType.a),
      ]);
      expect(result, hasLength(1));
    });

    test('keeps distinct cards and key types', () {
      final result = dedupeNestedNonces([
        pair(cuid: 5, sector: 1, keyType: NestedKeyType.a),
        pair(cuid: 5, sector: 1, keyType: NestedKeyType.b),
        pair(cuid: 6, sector: 1, keyType: NestedKeyType.a),
      ]);
      expect(result, hasLength(3));
    });

    // Key A and key B of one sector are two keys, not one. Without the B in
    // this case, dropping keyType from the dedupe key still passes - which it
    // did, and the cost downstream is severe: a key-blind dedupe drops one half
    // of every sector before the sector-at-a-time rule below ever sees it.
    test('the same sector key read twice is one key, but A and B are two', () {
      final a = single(sector: 3, keyType: NestedKeyType.a, dist: 0);
      final b = single(sector: 3, keyType: NestedKeyType.b, dist: 0);
      final aAgain = single(sector: 3, keyType: NestedKeyType.a, dist: 0);

      expect(dedupeNestedNonces([a, b, aAgain]), hasLength(2));
    });

    test('the same sector on two cards is two keys', () {
      final one = single(sector: 3, dist: 0);
      final other = single(sector: 3, dist: 0, cuid: 0x11223344);

      expect(dedupeNestedNonces([one, other]), hasLength(2));
    });
  });

  // The rule that decides which static-encrypted nonces can be skipped.
  //
  // Sector at a time, never key at a time. `buildStaticDicts` solves a sector's
  // two keys together, cross-filtering A against B on their shared seednt16,
  // and falls back to the parity-only set for a lone key. Dropping the known
  // half of a sector would leave the other half with no partner and a candidate
  // list several times *larger* - the opposite of the point, and invisible on
  // screen except as a card that takes much longer on the device.
  //
  // Driven directly rather than through the controller because that is what
  // makes the half-known case expressible at all: a filter driven through a run
  // answers the same for every nonce, so the branch this exists for cannot be
  // reached.
  group('splitKnownStatic', () {
    final known = BigInt.parse('A0A1A2A3A4A5', radix: 16);

    // The case the rule exists for. Attacking B alone would cost it the
    // cross-filter and make its dictionary larger than attacking both.
    test('a sector with one key known is attacked whole', () {
      final a = single(sector: 3, keyType: NestedKeyType.a, dist: 0);
      final b = single(sector: 3, keyType: NestedKeyType.b, dist: 0);

      final split = splitKnownStatic([a, b], (n) => n == a ? known : null);

      expect(split.attack, [a, b]);
      expect(split.known, isEmpty);
    });

    test('sectors are decided independently', () {
      final known3a = single(sector: 3, keyType: NestedKeyType.a, dist: 0);
      final known3b = single(sector: 3, keyType: NestedKeyType.b, dist: 0);
      final unknown4 = single(sector: 4, keyType: NestedKeyType.a, dist: 0);

      final split = splitKnownStatic([
        known3a,
        known3b,
        unknown4,
      ], (n) => n == unknown4 ? null : known);

      expect(split.attack, [unknown4]);
      expect(split.known.keys, [known3a, known3b]);
    });

    test('a lone key with no partner is still skipped when known', () {
      final only = single(sector: 7, keyType: NestedKeyType.a, dist: 0);

      final split = splitKnownStatic([only], (_) => known);

      expect(split.attack, isEmpty);
      expect(split.known, {only: known});
    });
  });
}
