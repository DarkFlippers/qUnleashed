import '../../../services/key_dicts/key_dict_document.dart';

/// A key typed one hex digit at a time into a fixed row of cells: the key
/// sheet's input on Android and iOS, where a hex pad stands in for the
/// keyboard.
///
/// Typing writes the digit under the cursor and moves on, so a typo anywhere
/// is fixed by moving onto it and typing the right digit. Nothing ever shifts:
/// backspace empties the cell before the cursor and moves the cursor back onto
/// it without pulling the digits after it along, and the cells are a key only
/// once every one of them holds a digit.
///
/// That is where this parts from the Flipper's own byte input
/// (`byte_input.c`), which edits a buffer that is always full - the NFC app's
/// Add key zeroes it first (`nfc_scene_key_dict.c`) - and whose backspace sets
/// the selected byte back to `00`. There, the digits nobody typed are a key
/// already, and one added after seven of twelve digits would be a wrong key
/// nobody was told about.
class KeyCells {
  KeyCells(this.length) : _digits = List<String?>.filled(length, null);

  /// Cells holding as much of [text] as can be the start of a key: all of it
  /// when it is one, its digits when it is hex and short, and none otherwise.
  ///
  /// Read the way [parseKeyInput] reads it, so spaces, colons and dashes do
  /// not count against it.
  factory KeyCells.from(String text, int length) {
    final cells = KeyCells(length);
    final parsed = parseKeyInput(text, length);
    if (parsed.problem == null || parsed.problem == KeyInputProblem.tooShort) {
      final digits = parsed.digits;
      for (var i = 0; i < digits.length; i++) {
        cells._digits[i] = digits[i];
      }
      cells._cursor = digits.length;
    }
    return cells;
  }

  /// How many digits a key has.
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

  /// The key, once every cell holds a digit.
  String? get key => filled == length ? _digits.join() : null;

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
  /// [ArgumentError], changing nothing, for anything but a key of this length
  /// as [parseKeyInput] returns it - upper-case hex, nothing between the
  /// digits - which is all typing could put in.
  void fill(String key) {
    if (parseKeyInput(key, length).key != key) {
      throw ArgumentError.value(key, 'key', 'not a $length-digit key');
    }
    for (var i = 0; i < length; i++) {
      _digits[i] = key[i];
    }
    _cursor = length;
  }
}
