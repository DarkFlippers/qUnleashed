// The hex input's cells on Android and iOS: one hex digit per cell, typed
// over in place. What is pinned here is what makes a key typed on the pad the
// key meant - nothing shifts, and nothing counts as a digit unless it was
// typed, pasted, or already in the line being edited.
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/hex_input/hex_cells.dart';

String _shown(HexCells cells) =>
    [for (var i = 0; i < cells.length; i++) cells.digitAt(i) ?? '_'].join();

HexCells _typed(String digits, int length) {
  final cells = HexCells(length);
  for (final digit in digits.split('')) {
    cells.type(int.parse(digit, radix: 16));
  }
  return cells;
}

void main() {
  test('digits go in one after another, upper-case', () {
    final cells = _typed('a0a1', 12);
    expect(_shown(cells), 'A0A1________');
    expect(cells.cursor, 4);
    expect(cells.filled, 4);
  });

  test('the cells are a key only once every one holds a digit', () {
    final cells = _typed('A0A1A2A3A4A', 12);
    expect(cells.key, isNull, reason: 'eleven digits are not a key');

    cells.type(5);
    expect(cells.key, 'A0A1A2A3A4A5');
    expect(cells.cursor, 12, reason: 'past the last cell');
  });

  test('typing past the last cell changes nothing', () {
    final cells = _typed('A0A1A2A3A4A5', 12)..type(0xF);
    expect(cells.key, 'A0A1A2A3A4A5');
  });

  test('a digit typed on a filled cell replaces it, and the rest stay', () {
    final cells = _typed('A0A1A2A3A4A5', 12)
      ..moveTo(3)
      ..type(0xF);
    expect(cells.key, 'A0AFA2A3A4A5');
    expect(cells.cursor, 4);
  });

  test('backspace empties the cell before the cursor and shifts nothing', () {
    final cells = _typed('A0A1A2A3A4A5', 12)
      ..moveTo(4)
      ..backspace();
    expect(_shown(cells), 'A0A_A2A3A4A5');
    expect(cells.cursor, 3, reason: 'on the emptied cell, to type it again');
    expect(cells.key, isNull);

    cells.type(1);
    expect(cells.key, 'A0A1A2A3A4A5');
  });

  test('backspace past the last cell empties the last one', () {
    final cells = _typed('A0A1A2A3A4A5', 12)..backspace();
    expect(_shown(cells), 'A0A1A2A3A4A_');
    expect(cells.cursor, 11);
  });

  test('backspace on the first cell does nothing', () {
    final cells = _typed('A', 12)..moveTo(0);
    cells.backspace();
    expect(_shown(cells), 'A___________');
    expect(cells.cursor, 0);
  });

  test('the cursor stays between the first cell and past the last', () {
    final cells = HexCells(8)..moveTo(-1);
    expect(cells.cursor, 0);
    cells.moveTo(9);
    expect(cells.cursor, 8);
  });

  test('a digit typed after a gap leaves the gap, which is not a key', () {
    final cells = HexCells(8)
      ..moveTo(7)
      ..type(1);
    expect(_shown(cells), '_______1');
    expect(cells.key, isNull);
  });

  test('fill puts a whole key in, the cursor past the last cell', () {
    final cells = _typed('12', 8)..fill('AABBCCDD');
    expect(cells.key, 'AABBCCDD');
    expect(cells.cursor, 8);
    for (final notOne in ['AABB', 'aabbccdd', 'GGGGGGGG', 'AA:BB:CC']) {
      expect(() => cells.fill(notOne), throwsArgumentError, reason: notOne);
    }
    expect(cells.key, 'AABBCCDD', reason: 'a refused fill changes nothing');
  });

  group('from', () {
    test('a key fills every cell', () {
      final cells = HexCells.from('a0:a1:a2 a3-a4a5', 12);
      expect(cells.key, 'A0A1A2A3A4A5');
      expect(cells.cursor, 12);
    });

    test('a short run of hex fills the start, the cursor after it', () {
      final cells = HexCells.from('A0A1A2A3A4A', 12);
      expect(_shown(cells), 'A0A1A2A3A4A_');
      expect(cells.cursor, 11);
    });

    test('anything else leaves every cell empty', () {
      for (final text in ['A0A1A2A3A4A5F', 'A0A1A2A3A4AG', '', '# note']) {
        final cells = HexCells.from(text, 12);
        expect(cells.filled, 0, reason: text);
        expect(cells.cursor, 0, reason: text);
      }
    });
  });

  test('typed is the run of digits from the first cell, up to a gap', () {
    expect(_typed('04A1', 8).typed, '04A1');
    final gap = _typed('04A1B2', 8)
      ..moveTo(2)
      ..backspace();
    expect(gap.typed, '0', reason: 'a UID is read from its first byte');
    expect(HexCells(8).typed, '');
  });

  group('resized', () {
    test('longer keeps every digit and the cursor, the rest empty', () {
      final cells = _typed('04A1B2C3', 8).resized(14);
      expect(_shown(cells), '04A1B2C3______');
      expect(cells.cursor, 8);
      expect(cells.key, isNull);
    });

    test('shorter keeps the digits that still fit, the cursor at most past '
        'the last cell', () {
      final cells = _typed('04A1B2C3D4E5F6', 14).resized(8);
      expect(cells.key, '04A1B2C3');
      expect(cells.cursor, 8);
    });

    test('leaves the cells it came from as they were', () {
      final cells = _typed('04A1', 8);
      cells.resized(14).type(0xF);
      expect(_shown(cells), '04A1____');
    });
  });
}
