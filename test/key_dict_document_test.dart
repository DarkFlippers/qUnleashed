// The user's key dictionary as the editor holds it: which lines the Flipper
// reads as which key, and what the editor writes back.
//
// The cases in the first group are the firmware's `keys_dict_read_key_line`
// read by hand (lib/toolbox/keys_dict.c in Unleashed): a line is a comment
// only with `#` in column 0, the line is cut to the key's length before its
// length is checked, and every pair of characters it keeps is parsed as a
// byte: a pair that is not hex leaves the byte the pair before it parsed.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/key_dicts/key_dict_document.dart';

const _mfc = 12;

KeyDictDocument _parse(String text, {int keyChars = _mfc}) =>
    KeyDictDocument.parse(text, keyChars: keyChars);

List<String?> _keys(KeyDictDocument doc) => [
  for (final line in doc.entries) line.key,
];

/// A dictionary of up to eight lines, keys and comments mixed.
KeyDictDocument _randomDoc(Random random) {
  final lines = [
    for (var i = random.nextInt(9); i > 0; i--)
      random.nextInt(3) == 0
          ? '# note $i'
          : random
                .nextInt(1 << 32)
                .toRadixString(16)
                .padLeft(12, '0')
                .toUpperCase(),
  ];
  return _parse(lines.isEmpty ? '' : '${lines.join('\n')}\n');
}

/// Some of [doc]'s entry indexes, ascending.
List<int> _someEntries(Random random, KeyDictDocument doc) => [
  for (var i = 0; i < doc.entries.length; i++)
    if (random.nextBool()) i,
];

void main() {
  group('reading a line as the Flipper does', () {
    test('a plain key is a key, upper-cased', () {
      final doc = _parse('a0a1a2a3a4a5\n');
      expect(doc.entries.single.kind, KeyLineKind.key);
      expect(doc.entries.single.key, 'A0A1A2A3A4A5');
    });

    test('a comment needs # in column 0; anything else is not an entry', () {
      final doc = _parse('# header\n\n   \nA0A1A2A3A4A5\n');
      expect(_keys(doc), ['A0A1A2A3A4A5']);
      expect(doc.lines.map((l) => l.kind), [
        KeyLineKind.comment,
        KeyLineKind.blank,
        KeyLineKind.blank,
        KeyLineKind.key,
      ]);
    });

    test('CRLF and trailing whitespace are the same key', () {
      // The firmware strips \r anywhere and reads only the key's length, so
      // neither changes what it tries.
      final doc = _parse('A0A1A2A3A4A5\r\nB0B1B2B3B4B5  \n');
      expect(_keys(doc), ['A0A1A2A3A4A5', 'B0B1B2B3B4B5']);
    });

    test('an inline note is kept as a comment above its key', () {
      final doc = _parse('A0A1A2A3A4A5 # hotel\n');
      expect(doc.lines, hasLength(2));
      expect(doc.lines.first.kind, KeyLineKind.comment);
      expect(doc.lines.first.text, '# hotel');
      expect(doc.entries.single.key, 'A0A1A2A3A4A5');
    });

    test('an indented key is misread: the spaces are read as part of it', () {
      final line = _parse('  A0A1A2A3A4A5\n').entries.single;
      expect(line.kind, KeyLineKind.problem);
      expect(line.problem, KeyLineProblem.misread);
      expect(
        line.flipperReads,
        isNull,
        reason: 'what it reads is not hex, so there is no key to name',
      );
      expect(line.text, '  A0A1A2A3A4A5', reason: 'kept verbatim');
    });

    test('an indented comment is hidden, and written back in column 0', () {
      // Only column 0 makes a comment to the firmware, which reads twelve
      // characters of "  # some note" as a key and tries garbage. The editor
      // treats it as the comment it was meant to be: hiding it loses nothing,
      // and the next save moves it to column 0, where the Flipper skips it.
      final doc = _parse('  # some note here\n');
      expect(doc.entries, isEmpty);
      expect(doc.serialize(), '# some note here\n');
    });

    test('trailing text after a key: the Flipper reads the key part', () {
      final line = _parse('A0A1A2A3A4A5ZZ\n').entries.single;
      expect(line.kind, KeyLineKind.problem);
      expect(line.problem, KeyLineProblem.misread);
      expect(line.flipperReads, 'A0A1A2A3A4A5');
    });

    test('one digit short: the newline is read as the last digit', () {
      final line = _parse('A0A1A2A3A4A\n').entries.single;
      expect(line.problem, KeyLineProblem.misread);
      expect(line.flipperReads, isNull);
    });

    test('two digits short or more: the Flipper skips the line', () {
      final line = _parse('A0A1A2A3A4\n').entries.single;
      expect(line.problem, KeyLineProblem.skipped);
    });

    test('non-hex of the right length is misread, with no key to show', () {
      final line = _parse('A0A1A2A3A4AG\n').entries.single;
      expect(line.problem, KeyLineProblem.misread);
      expect(line.flipperReads, isNull);
    });

    test('a T5577 password is eight digits', () {
      final doc = _parse('51243648\n', keyChars: 8);
      expect(doc.entries.single.key, '51243648');
    });

    test('a file without a final newline still reads its last key', () {
      expect(_keys(_parse('A0A1A2A3A4A5')), ['A0A1A2A3A4A5']);
    });
  });

  group('writing back', () {
    test('an empty dictionary is an empty file', () {
      expect(KeyDictDocument.empty(keyChars: _mfc).serialize(), '');
    });

    test('every line ends in LF, upper-case, nothing else', () {
      // keys_dict_delete_key seeks back exactly key + 1 bytes, so a CR or a
      // trailing space on a line corrupts the key next to the one deleted.
      final doc = _parse('# head\r\na0a1a2a3a4a5  \r\nB0B1B2B3B4B5 # n\r\n');
      expect(doc.serialize(), '# head\nA0A1A2A3A4A5\n# n\nB0B1B2B3B4B5\n');
    });

    test('a problem line is written back as it was read', () {
      const text = '  A0A1A2A3A4A5\nA0A1\n';
      expect(_parse(text).serialize(), text);
    });
  });

  group('edits', () {
    final base = _parse(
      '# header\n'
      'A0A1A2A3A4A5\n'
      '# note on B\n'
      'B0B1B2B3B4B5\n'
      'C0C1C2C3C4C5\n',
    );

    test('insert at the top goes below the header comment', () {
      final doc = base.insertKey('ffffffffffff', 0);
      expect(_keys(doc).first, 'FFFFFFFFFFFF');
      expect(doc.lines.first.text, '# header', reason: 'comments stay put');
    });

    test('insert at the bottom goes after the last key', () {
      final doc = base.insertKey('FFFFFFFFFFFF', base.entries.length);
      expect(_keys(doc).last, 'FFFFFFFFFFFF');
    });

    test('insert into a file with no keys goes at its end', () {
      final doc = _parse('# only a comment\n').insertKey('FFFFFFFFFFFF', 0);
      expect(doc.serialize(), '# only a comment\nFFFFFFFFFFFF\n');
    });

    test('insert refuses a key of the wrong shape', () {
      expect(() => base.insertKey('FFFF', 0), throwsArgumentError);
      expect(() => base.insertKey('GGGGGGGGGGGG', 0), throwsArgumentError);
    });

    test('remove takes the line and leaves the comments', () {
      final doc = base.removeEntries({1});
      expect(_keys(doc), ['A0A1A2A3A4A5', 'C0C1C2C3C4C5']);
      expect(
        doc.lines.where((l) => l.kind == KeyLineKind.comment),
        hasLength(2),
      );
    });

    test('remove several takes those entries and leaves the comments', () {
      final doc = base.removeEntries({0, 2});
      expect(_keys(doc), ['B0B1B2B3B4B5']);
      expect(doc.lines.map((l) => l.text), [
        '# header',
        '# note on B',
        'B0B1B2B3B4B5',
      ]);
      expect(identical(base.removeEntries({}), base), isTrue);
    });

    test('move down: the index is where it ends up', () {
      expect(_keys(base.move(0, 2)), [
        'B0B1B2B3B4B5',
        'C0C1C2C3C4C5',
        'A0A1A2A3A4A5',
      ]);
    });

    test('move up to the top', () {
      expect(_keys(base.move(2, 0)), [
        'C0C1C2C3C4C5',
        'A0A1A2A3A4A5',
        'B0B1B2B3B4B5',
      ]);
    });

    test('move one down, between two others', () {
      expect(_keys(base.move(0, 1)), [
        'B0B1B2B3B4B5',
        'A0A1A2A3A4A5',
        'C0C1C2C3C4C5',
      ]);
    });

    test('a move and its reverse restore the order, not the comments', () {
      // Comments are hidden and stay where they are: only key lines move. So
      // A, taken to the bottom and back to the top, comes back below the
      // header and above the note it was never next to.
      final doc = base.move(0, 2).move(2, 0);
      expect(_keys(doc), _keys(base));
      expect(
        doc.serialize(),
        '# header\n# note on B\nA0A1A2A3A4A5\nB0B1B2B3B4B5\nC0C1C2C3C4C5\n',
      );
    });

    test('a move with no comments between keys and back is the same file', () {
      final plain = _parse('A0A1A2A3A4A5\nB0B1B2B3B4B5\nC0C1C2C3C4C5\n');
      expect(plain.move(0, 2).move(2, 0).serialize(), plain.serialize());
    });

    test('replace keeps the position', () {
      expect(_keys(base.replaceAt(1, 'dddddddddddd')), [
        'A0A1A2A3A4A5',
        'DDDDDDDDDDDD',
        'C0C1C2C3C4C5',
      ]);
    });

    test('restore puts a removed problem line back verbatim', () {
      final doc = _parse('A0A1A2A3A4A5\n  BADLINE_XYZ\n');
      final line = doc.entries[1];
      final restored = doc.removeEntries({1}).restoreEntries([
        (line: line, at: 1),
      ]);
      expect(restored.serialize(), doc.serialize());
    });

    test('several moved to an end at once land where moving each in turn '
        'puts them', () {
      final random = Random(1);
      for (var round = 0; round < 500; round++) {
        final doc = _randomDoc(random);
        final at = _someEntries(random, doc);
        for (final top in [true, false]) {
          var inTurn = doc;
          for (final (n, line) in [
            for (final i in at) doc.entries[i],
          ].indexed) {
            final from = inTurn.entries.indexOf(line);
            inTurn = inTurn.move(from, top ? n : inTurn.entries.length - 1);
          }
          expect(
            doc.moveEntries(at.toSet(), top: top).serialize(),
            inTurn.serialize(),
            reason: '${doc.serialize()}moving $at to the top: $top',
          );
        }
      }
    });

    test('several put back at once land where putting each back in turn '
        'puts them, also into a list with fewer lines since', () {
      final random = Random(2);
      for (var round = 0; round < 500; round++) {
        final doc = _randomDoc(random);
        final at = _someEntries(random, doc);
        final removed = [for (final i in at) (line: doc.entries[i], at: i)];
        var left = doc.removeEntries(at.toSet());
        if (random.nextBool()) {
          left = left.removeEntries(_someEntries(random, left).toSet());
        }
        var inTurn = left;
        for (final (:line, :at) in removed) {
          inTurn = inTurn.insertKey(
            line.key!,
            at.clamp(0, inTurn.entries.length),
          );
        }
        expect(
          left.restoreEntries(removed).serialize(),
          inTurn.serialize(),
          reason: '${left.serialize()}putting back $removed',
        );
      }
    });

    test('one put back past the end goes after the last key, above a '
        'comment below it', () {
      final doc = _parse('A0A1A2A3A4A5\nB0B1B2B3B4B5\nC0C1C2C3C4C5\n# tail\n');
      final c = doc.entries[2];
      final left = doc.removeEntries({2}).removeEntries({1});
      expect(
        left.restoreEntries([(line: c, at: 2)]).serialize(),
        'A0A1A2A3A4A5\nC0C1C2C3C4C5\n# tail\n',
      );
    });

    test('putting back skips a line already back, in any order given', () {
      final doc = _parse('A0A1A2A3A4A5\nB0B1B2B3B4B5\nC0C1C2C3C4C5\n');
      final [a, b, c] = doc.entries;
      final left = doc.removeEntries({0, 2});
      final back = left.restoreEntries([
        (line: c, at: 2),
        (line: b, at: 1),
        (line: a, at: 0),
      ]);
      expect(back.serialize(), doc.serialize());
      expect(back.lines.where((l) => identical(l, b)), hasLength(1));
      expect(identical(back.restoreEntries([(line: a, at: 0)]), back), isTrue);
    });

    test('a move that moves nothing is no edit', () {
      final doc = _parse('A0A1A2A3A4A5\nB0B1B2B3B4B5\nC0C1C2C3C4C5\n');
      expect(identical(doc.moveEntries({1, 2}, top: false), doc), isTrue);
      expect(identical(doc.moveEntries({0, 1}, top: true), doc), isTrue);
      expect(identical(doc.moveEntries({0, 2}, top: false), doc), isFalse);
    });

    test('keys holds every key once', () {
      final doc = _parse('A0A1A2A3A4A5\nA0A1A2A3A4A5\n');
      expect(doc.entries, hasLength(2));
      expect(doc.keys, {'A0A1A2A3A4A5'});
    });
  });

  group("the recovery tools' copy", () {
    test(
      'entries only in the copy go on top, in its order, below a header',
      () {
        final doc = _parse('# header\nA0A1A2A3A4A5\n');
        final copy = _parse('C0C1C2C3C4C5\nA0A1A2A3A4A5\nB0B1B2B3B4B5\n');

        final merged = doc.absorb(copy);
        expect(_keys(merged), ['C0C1C2C3C4C5', 'B0B1B2B3B4B5', 'A0A1A2A3A4A5']);
        expect(merged.lines.first.text, '# header');
      },
    );

    test('a copy with nothing new gives back the same document', () {
      final doc = _parse('A0A1A2A3A4A5\nB0B1B2B3B4B5\n');
      expect(identical(doc.absorb(_parse('b0b1b2b3b4b5\n')), doc), isTrue);
    });

    test('a problem line in both is one line', () {
      final doc = _parse('A0A1A2A3A4A5\n  BAD\n');
      final merged = doc.absorb(_parse('  bad  \n'));
      expect(merged.entries, hasLength(2));
    });

    test("the copy's comments stay out", () {
      final merged = _parse('').absorb(_parse('# old\nA0A1A2A3A4A5\n'));
      expect(merged.serialize(), 'A0A1A2A3A4A5\n');
    });
  });

  group('typed input', () {
    test('separators are dropped and case is folded', () {
      final parsed = parseKeyInput('a0:a1-a2 a3a4a5', _mfc);
      expect(parsed.key, 'A0A1A2A3A4A5');
      expect(parsed.problem, isNull);
    });

    test('each problem is named', () {
      expect(parseKeyInput('', _mfc).problem, KeyInputProblem.empty);
      expect(parseKeyInput('XYZ', _mfc).problem, KeyInputProblem.notHex);
      expect(parseKeyInput('A0A1', _mfc).problem, KeyInputProblem.tooShort);
      expect(
        parseKeyInput('A0A1A2A3A4A5A6', _mfc).problem,
        KeyInputProblem.tooLong,
      );
    });

    test('groupKey spaces every four digits', () {
      expect(groupKey('A0A1A2A3A4A5'), 'A0A1 A2A3 A4A5');
      expect(groupKey('51243648'), '5124 3648');
    });
  });
}
