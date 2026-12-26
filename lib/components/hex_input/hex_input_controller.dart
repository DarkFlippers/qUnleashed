import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart';
import 'package:super_clipboard/super_clipboard.dart';

import '../../services/guarded.dart';
import '../../services/key_dicts/key_dict_document.dart';
import '../../services/logging.dart';
import 'hex_cells.dart';

/// Why a paste put nothing in.
enum HexPasteMiss {
  /// The clipboard holds no text, or text that is not exactly one value of
  /// the cells' length.
  noValue,

  /// The clipboard could not be read: the platform failed to hand it over.
  /// A paste the user refused on iOS comes back as no text instead, the same
  /// as an empty clipboard - [noValue].
  unreadable,
}

/// [HexCells] being typed into, shared by the cells' view and `HexPad` - which
/// may sit apart, the pad docked at the bottom of a page.
///
/// Every edit but a resize takes the keyboard back to the cells' [focus], for
/// a pad key pressed from a hardware keyboard after Tab.
class HexInputController extends ChangeNotifier {
  HexInputController(
    int length, {
    required this.area,
    String initial = '',
    String focusLabel = 'hex cells',
  }) : _cells = HexCells.from(initial, length),
       focus = FocusNode(debugLabel: focusLabel);

  /// The area's tag, such as `[KeyDict]`, on what a paste logs.
  final String area;

  /// The cells' own focus, which a hardware keyboard types into.
  final FocusNode focus;

  HexCells _cells;
  HexPasteMiss? _pasteMiss;

  /// Counts what was done to the cells - digits, backspaces, cursor moves, a
  /// resize, a [fill], though not a paste's own fill - so a paste can tell they
  /// were touched while it waited for the clipboard.
  int _edits = 0;
  bool _disposed = false;

  HexCells get cells => _cells;

  /// The value, once every cell holds a digit.
  String? get value => _cells.key;

  /// What the last paste found instead of a value, until the cells are next
  /// edited or a paste finds one.
  HexPasteMiss? get pasteMiss => _pasteMiss;

  /// Writes [digit], 0 to 15, under the cursor and moves on.
  void type(int digit) => _edit(() => _cells.type(digit));

  /// Empties the cell before the cursor and moves onto it.
  void backspace() => _edit(_cells.backspace);

  /// Moves the cursor [by] cells, clamped to the ends.
  void move(int by) => _edit(() => _cells.moveTo(_cells.cursor + by));

  /// Puts the cursor on [cell].
  void moveTo(int cell) => _edit(() => _cells.moveTo(cell));

  /// Puts [value] in every cell, the cursor past the last, as an edit: a
  /// paste still reading the clipboard gives way to it. [value] is
  /// upper-case hex of the cells' length; anything else throws, changing
  /// nothing. Unlike a typed edit it leaves the keyboard where it is: a
  /// button that filled the cells keeps it, so its Enter fills them again.
  void fill(String value) => _edit(() => _cells.fill(value), takeFocus: false);

  /// Takes [length] digits from now on, each digit that still has a cell
  /// kept in it.
  void resize(int length) {
    if (length == _cells.length) return;
    _edit(() => _cells = _cells.resized(length), takeFocus: false);
  }

  /// Runs [change] on the cells, and drops what a paste said: it was about
  /// the clipboard, and the value has moved on since.
  void _edit(void Function() change, {bool takeFocus = true}) {
    change();
    _edits++;
    _pasteMiss = null;
    notifyListeners();
    if (takeFocus) focus.requestFocus();
  }

  /// Fills the cells from the clipboard, from the pad's Paste or Ctrl/Cmd+V.
  void paste() {
    focus.requestFocus();
    final edits = _edits;
    unawaited(
      guarded(
        '$area paste',
        () => _paste(edits),
        onFailure: (_) {
          // As a paste that read the clipboard: what was typed since is newer.
          if (_disposed || edits != _edits) return;
          _pasteMiss = HexPasteMiss.unreadable;
          notifyListeners();
        },
      ),
    );
  }

  Future<void> _paste(int edits) async {
    String? text;
    var unreadable = false;
    try {
      final reader = await SystemClipboard.instance?.read();
      text = await reader?.readValue(Formats.plainText);
      // A paste the user refused on iOS comes back as no text, the same as an
      // empty clipboard: iOS's read() prompts for paste access, which is fine
      // for a paste the user asked for. A read the platform could not finish
      // throws instead, and that is what unreadable is for.
    } on PlatformException catch (e, st) {
      LogService.caught(
        '$area reading the clipboard failed: ${LogService.describe(e, st)}',
      );
      unreadable = true;
    }
    // Anything done to the cells while the clipboard was read is newer than
    // it: the paste gives way.
    if (_disposed || edits != _edits) return;
    final value = text == null ? null : parseKeyInput(text, _cells.length).key;
    if (value != null) _cells.fill(value);
    _pasteMiss = value != null
        ? null
        : unreadable
        ? HexPasteMiss.unreadable
        : HexPasteMiss.noValue;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    focus.dispose();
    super.dispose();
  }
}
