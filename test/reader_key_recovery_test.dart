// The reader loop Recover and the reader-key wizard share, called directly.
//
// recover_reader_keys_test.dart pins what the loop finds through Recover's
// rows. These pin what the wizard reads off it instead: the keys in the order
// the reader used them, every line counted once whatever happened to it, and
// a failure handed back rather than turned into a row.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/key_nonce_parser.dart';
import 'package:qunleashed/pages/tools/mifare/reader_key_recovery.dart';

import 'recover_reader_keys_test.dart'
    show FakeReaderCrack, FakeReaderKeys, keyHex, keyOf, line;

typedef _Run = ({
  ReaderRecovery recovery,
  List<BigInt> onKey,
  int lines,
  FakeReaderCrack crack,
});

Future<_Run> _recover(
  List<String> lines, {
  Set<String> dictionary = const {},
  bool Function()? shouldStop,
  void Function(int attacked)? onAttack,
}) async {
  final crack = FakeReaderCrack(onAttack: onAttack);
  final keys = <BigInt>[];
  var counted = 0;
  final recovery = await recoverReaderKeys(
    KeyNonceParser.parse(lines.join('\n')),
    recoverer: crack,
    filterOver: FakeReaderKeys.new,
    dictionaries: FakeReaderKeys(dictionary),
    onKey: keys.add,
    onLines: (n) => counted += n,
    shouldStop: shouldStop,
    logTag: 'test',
  );
  return (recovery: recovery, onKey: keys, lines: counted, crack: crack);
}

void main() {
  test('gives each key once, in the order the reader used them', () async {
    final run = await _recover([line(2, 2), line(1, 1), line(2, 2)]);

    expect(run.recovery.keys, [keyOf(2), keyOf(1)]);
    expect(run.onKey, run.recovery.keys);
    expect(run.recovery.attacked, isTrue);
    expect(run.recovery.stopped, isFalse);
    expect(run.recovery.failure, isNull);
    expect(run.lines, 3);
  });

  test('pairs halves across lines: a reader cycling two keys', () async {
    final run = await _recover([line(1, 2), line(1, 2)]);

    expect(run.recovery.keys, [keyOf(1), keyOf(2)]);
  });

  test('a key the dictionaries hold is given without an attack', () async {
    final run = await _recover(
      [line(1, 1), line(1, 1)],
      dictionary: {keyHex(1)},
    );

    expect(run.recovery.keys, [keyOf(1)]);
    expect(run.recovery.attacked, isFalse);
    expect(run.crack.attacked, 0);
  });

  test('a found-keys filter that throws costs attacks, not keys', () async {
    final crack = FakeReaderCrack();
    final recovery = await recoverReaderKeys(
      KeyNonceParser.parse([line(1, 1), line(1, 1)].join('\n')),
      recoverer: crack,
      filterOver: (_) => throw StateError('no engine'),
      logTag: 'test',
    );

    expect(recovery.keys, [keyOf(1)]);
    expect(
      crack.attacked,
      3,
      reason: 'with no filter, each half with a partner after it cracks',
    );
  });

  test('stopping before the first attack finds nothing, and says so', () async {
    final run = await _recover([line(1, 1)], shouldStop: () => true);

    expect(run.recovery.keys, isEmpty);
    expect(run.recovery.stopped, isTrue);
    expect(run.crack.attacked, 0);
  });

  test(
    'an attack that throws is handed back, its lines still counted',
    () async {
      final run = await _recover(
        [line(1, 1), line(2, 2), line(3, 3)],
        onAttack: (attacked) {
          if (attacked == 2) throw StateError('engine gone');
        },
      );

      expect(run.recovery.keys, [keyOf(1)]);
      expect(run.recovery.failure?.error, isA<StateError>());
      expect(run.lines, 3, reason: 'the lines given up are counted as done');
      expect(
        run.crack.attacked,
        2,
        reason: 'nothing is attacked after a throw',
      );
    },
  );
}
