import '../../services/key_dicts/key_dict_document.dart';

/// A value of fixed length - a key, a password, a UID - typed one hex digit
/// at a time into a row of cells: the input on Android and iOS, where
/// `HexPad` stands in for the keyboard.
///
/// Typing writes the digit under the cursor and moves on, so a typo anywhere
/// is fixed by moving onto it and typing the right digit. Nothing ever shifts:
/// backspace empties the cell before the cursor and moves the cursor back onto
/// it without pulling the digits after it along, and the cells are a value
/// only once every one of them holds a digit.
///
/// That is where this parts from the Flipper's own byte input
/// (`byte_input.c`), which edits a buffer that is always full - the NFC app's
/// Add key zeroes it first (`nfc_scene_key_dict.c`) - and whose backspace sets
/// the selected byte back to `00`. There, the digits nobody typed are a key
/// already, and one added after seven of twelve digits would be a wrong key
/// nobody was told about.
class HexCells {
  HexCells(this.length)
    : assert(length > 0),
      _digits = List<String?>.filled(length, null);

  /// Cells holding as much of [text] as can be the start of a value: all of
  /// it when it is one, its digits when it is hex and short, and none
  /// otherwise.
  ///
  /// Read the way [parseKeyInput] reads it, so spaces, colons and dashes do
  /// not count against it.
  factory HexCells.from(String text, int length) {
    final cells = HexCells(length);
    final parsed = parseKeyInput(text, length);
    if (parsed.problem == null || parsed.problem == KeyInputProblem.tooShort) {
      cells._digits.setAll(0, parsed.digits.split(''));
      cells._cursor = parsed.digits.length;
    }
    return cells;
  }

  /// How many digits a value has.
  final int length;

  final List<String?> _digits;
  int _cursor = 0;

  /// The cell typing writes to, from 0 to [length]. [length] is past the last
  /// cell: typing there does nothing, and backspace empties the last cell.
  int get cursor => _cursor;

  /// The digit in cell [index], upper-case, or null while it is empty.
  String? digitAt(int index) => _digits[index];

  /// How many cells hold a digit.
  int get filled => _digits.where((digit) => digit != null).length;

  /// The value, once every cell holds a digit.
  String? get key => filled == length ? _digits.join() : null;

  /// The digits from the first cell up to the first empty one: what reads as
  /// typed so far, in order.
  String get typed => _digits.takeWhile((digit) => digit != null).join();

  /// Writes [value], 0 to 15, under the cursor and moves to the next cell.
  void type(int value) {
    RangeError.checkValueInInterval(value, 0, 15, 'value');
    if (_cursor == length) return;
    _digits[_cursor++] = value.toRadixString(16).toUpperCase();
  }

  /// Empties the cell before the cursor and moves onto it.
  void backspace() {
    if (_cursor == 0) return;
    _digits[--_cursor] = null;
  }

  /// Puts the cursor on [cell], or past the last one for [length]. Anything
  /// outside that is clamped to it, so an arrow at either end stays there.
  void moveTo(int cell) => _cursor = cell.clamp(0, length);

  /// Puts [key] in every cell, the cursor past the last. Throws an
  /// [ArgumentError], changing nothing, for anything but a value of this
  /// length as [parseKeyInput] returns it - upper-case hex, nothing between
  /// the digits - which is all typing could put in.
  void fill(String key) {
    if (parseKeyInput(key, length).key != key) {
      throw ArgumentError.value(key, 'key', 'not a $length-digit key');
    }
    _digits.setAll(0, key.split(''));
    _cursor = length;
  }

  /// These cells at [length] digits: each digit that still has a cell stays
  /// in it, and the cursor is clamped to the new end.
  HexCells resized(int length) {
    final cells = HexCells(length);
    for (var i = 0; i < length && i < this.length; i++) {
      cells._digits[i] = _digits[i];
    }
    cells._cursor = _cursor.clamp(0, length);
    return cells;
  }
}
