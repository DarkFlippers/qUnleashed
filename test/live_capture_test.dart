// A capture followed as the Flipper sends each reader auth. What goes wrong
// quietly here: a capture called complete before the reader tried every key
// twice, so it stops with a key missing; one never complete, so it never
// stops; or a reader going round on keys already found counted as news, so
// the stop never comes either.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/live_capture.dart';
import 'package:qunleashed/pages/tools/mifare/mfc_dump.dart';

import 'recover_reader_keys_test.dart'
    show FakeReaderCrack, FakeReaderKeys, keyHex, liveFailed;

const _cuid = 0x11111111;

LiveCapture _capture({FakeReaderCrack? recoverer}) {
  final capture = LiveCapture(
    cuid: _cuid,
    recoverer: recoverer ?? FakeReaderCrack(),
    filterOver: FakeReaderKeys.new,
  );
  addTearDown(capture.dispose);
  return capture;
}

/// What [capture] made of [lines]: whether each was news.
Future<List<bool>> _take(LiveCapture capture, List<String> lines) async => [
  for (final auth in parseLiveLines(lines.join('\n')).auths)
    await capture.take(auth),
];

/// One pass of a reader that tries key 4 on sector 14, then keys 1, 2 and 3
/// on sector 0, as the reader this was built for does on every tap.
List<String> _pass() => [
  liveFailed(4, sector: 14),
  liveFailed(1),
  liveFailed(2),
  liveFailed(3),
];

void main() {
  test(
    'counts as to crack only the sector keys the reader failed with',
    () async {
      final capture = _capture();

      await _take(capture, [
        'Sec 1 key A ok',
        'Sec 14 key B nested_failed',
        liveFailed(1),
      ]);

      expect(capture.tries.keys, hasLength(3));
      expect(capture.cracking, {(0, MfcKeyType.a)});
    },
  );

  group('the lines', () {
    test('give each auth, its try only when it failed', () {
      final (:auths, :dropped) = parseLiveLines(
        'Sec 0 key A failed nt 0000abcd nr 12345678 ar 9abcdef0\n'
        'Sec 14 key B ok\n'
        'Sec 1 key A nested_failed\n',
      );

      expect(auths, [
        (
          slot: (0, MfcKeyType.a),
          accepted: false,
          attempt: (nt: 0xabcd, nr: 0x12345678, ar: 0x9abcdef0),
        ),
        (slot: (14, MfcKeyType.b), accepted: true, attempt: null),
        (slot: (1, MfcKeyType.a), accepted: false, attempt: null),
      ]);
      expect(dropped, isNull);
    });

    test('give what the Flipper dropped, and skip what they do not know', () {
      final (:auths, :dropped) = parseLiveLines(
        'Dropped 3\n'
        'Sec 0 key A failed\n'
        'Sec 0 key A ok nt 0000abcd nr 12345678 ar 9abcdef0\n'
        'Sec 0 key C ok\n'
        'Sec 0 key A ok extra\n'
        '\n',
      );

      expect(auths, isEmpty);
      expect(dropped, 3);
    });
  });

  group('a reader cycling its keys', () {
    test('gives nothing on its first pass, and is not complete', () async {
      final capture = _capture();

      expect(await _take(capture, _pass()), everyElement(isTrue));

      expect(capture.keys, isEmpty);
      expect(capture.complete, isFalse);
      expect(capture.tries, {(14, MfcKeyType.a): 1, (0, MfcKeyType.a): 3});
    });

    test('gives each key on the second, in the order tried, and is complete '
        'only with the last', () async {
      final capture = _capture();
      await _take(capture, _pass());

      final second = _pass();
      for (final line in second.take(3)) {
        await _take(capture, [line]);
        expect(capture.complete, isFalse);
      }
      await _take(capture, [second.last]);

      expect(capture.keys, [
        (slot: (14, MfcKeyType.a), key: keyHex(4)),
        (slot: (0, MfcKeyType.a), key: keyHex(1)),
        (slot: (0, MfcKeyType.a), key: keyHex(2)),
        (slot: (0, MfcKeyType.a), key: keyHex(3)),
      ]);
      expect(capture.complete, isTrue);
    });

    test('going round again is not news, and cracks nothing', () async {
      final recoverer = FakeReaderCrack();
      final capture = _capture(recoverer: recoverer);
      await _take(capture, [..._pass(), ..._pass()]);
      final attacked = recoverer.attacked;

      expect(await _take(capture, _pass()), everyElement(isFalse));
      expect(recoverer.attacked, attacked);
      expect(capture.complete, isTrue);
    });

    test('a key never tried before, after the rest, is news and undoes '
        'complete', () async {
      final capture = _capture();
      await _take(capture, [..._pass(), ..._pass()]);

      expect(await _take(capture, [liveFailed(5)]), [isTrue]);
      expect(capture.complete, isFalse);
    });
  });

  test('a try is paired with the eight before it, not further', () async {
    final capture = _capture();
    await _take(capture, [
      liveFailed(1),
      for (var id = 10; id < 18; id++) liveFailed(id),
      liveFailed(1),
    ]);

    expect(capture.keys, isEmpty);
  });

  test('a key found on one sector opens its tries on another', () async {
    final capture = _capture();
    await _take(capture, [liveFailed(1, sector: 1), liveFailed(1, sector: 1)]);

    expect(await _take(capture, [liveFailed(1, sector: 2)]), [isTrue]);
    expect(capture.keys.last, (slot: (2, MfcKeyType.a), key: keyHex(1)));
    expect(capture.complete, isTrue);
  });

  test(
    'disposed while a crack runs, builds no filter and takes no more',
    () async {
      var filters = 0;
      final capture = LiveCapture(
        cuid: _cuid,
        recoverer: FakeReaderCrack(),
        filterOver: (keys) {
          filters++;
          return FakeReaderKeys(keys);
        },
      );
      await _take(capture, [liveFailed(1)]);

      final cracking = capture.take(parseLiveLines(liveFailed(1)).auths.single);
      capture.dispose();

      expect(await cracking, isFalse);
      expect(filters, 0);
      expect(await _take(capture, ['Sec 5 key A ok']), [isFalse]);
    },
  );

  test(
    'a key used on two sector keys is complete once tried twice on each',
    () async {
      final capture = _capture();
      List<String> pass() => [
        liveFailed(1, sector: 1),
        liveFailed(1, sector: 2),
      ];

      await _take(capture, [...pass(), ...pass()]);

      expect(capture.keys, [
        (slot: (1, MfcKeyType.a), key: keyHex(1)),
        (slot: (2, MfcKeyType.a), key: keyHex(1)),
      ]);
      expect(capture.complete, isTrue);
    },
  );

  test('a reader whose auths succeed, with no try to crack, is never '
      'complete', () async {
    final capture = _capture();

    expect(await _take(capture, ['Sec 0 key A ok', 'Sec 0 key A ok']), [
      isTrue,
      isFalse,
    ]);
    expect(capture.complete, isFalse);
  });
}
