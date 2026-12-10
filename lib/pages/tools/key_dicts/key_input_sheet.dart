import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../services/guarded.dart';
import '../../../services/key_dicts/key_dict_document.dart';
import '../../../services/localization/l10n.dart';
import '../../../services/logging.dart';
import '../../../theme/theme.dart';
import 'key_cells.dart';
import 'key_pad.dart';
import 'kinds.dart';

/// A key, and whether it goes at the top of the list.
typedef KeyInput = ({String key, bool top});

/// Asks for one key of [kind]'s dictionary.
///
/// [taken] is the user's list as it stands: a key already in it is refused,
/// because a second copy is only the same try again. A key in the built-in
/// list is not - the user's list is tried first, so a copy there is a key
/// tried sooner - and [isBuiltIn] is only asked so the sheet can say so.
///
/// [editing] drops the choice of where the key goes: an edit stays where the
/// line it replaces was.
///
/// On Android and iOS, phones and tablets alike, the key is typed on a hex pad
/// into one cell per digit, so it cannot hold anything but hex or run past its
/// length; see [KeyCells]. On a desktop, which has a keyboard, it is a text
/// field read by [parseKeyInput].
Future<KeyInput?> showKeyInputSheet(
  BuildContext context, {
  required KeyDictKind kind,
  required Set<String> taken,
  required bool Function(String key) isBuiltIn,
  String initial = '',
  bool editing = false,
}) {
  final colors = context.appColors;
  return showModalBottomSheet<KeyInput>(
    context: context,
    isScrollControlled: true,
    backgroundColor: colors.card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _KeyInputSheet(
      kind: kind,
      taken: taken,
      isBuiltIn: isBuiltIn,
      initial: initial,
      editing: editing,
    ),
  );
}

/// Why a paste put no key in.
enum _PasteMiss {
  /// The clipboard holds no text, or text that is not exactly one key.
  noKey,

  /// The clipboard could not be read: the user refused the paste, or the
  /// platform failed.
  unreadable,
}

class _KeyInputSheet extends StatefulWidget {
  const _KeyInputSheet({
    required this.kind,
    required this.taken,
    required this.isBuiltIn,
    required this.initial,
    required this.editing,
  });

  final KeyDictKind kind;
  final Set<String> taken;
  final bool Function(String key) isBuiltIn;
  final String initial;
  final bool editing;

  @override
  State<_KeyInputSheet> createState() => _KeyInputSheetState();
}

class _KeyInputSheetState extends State<_KeyInputSheet> {
  late final _field = TextEditingController(text: widget.initial);
  late final _cells = KeyCells.from(widget.initial, widget.kind.keyChars);

  /// The line being edited, while it does not read as one key even without
  /// spaces, colons and dashes: it cannot go into the cells whole, so it
  /// stays in view while the key it should have been is typed. A misread line
  /// that does read as one - an indented key, `A0:A1:...` - opens with that
  /// key in them.
  late final _line =
      widget.editing &&
          parseKeyInput(widget.initial, widget.kind.keyChars).key == null
      ? widget.initial
      : null;

  /// The bottom by default, where a list is added to; the top, tried first,
  /// is one tap away.
  bool _top = false;

  /// What the last paste found instead of a key, until the cells are next
  /// edited or a paste finds one.
  _PasteMiss? _pasteMiss;

  /// Counts what was done to the cells - digits, backspaces, cursor moves,
  /// though not a paste's own fill - so a paste can tell they were touched
  /// while it waited for the clipboard.
  int _edits = 0;

  /// The cells' own focus, which a hardware keyboard types into.
  final _cellsFocus = FocusNode(debugLabel: 'key cells');

  @override
  void dispose() {
    _field.dispose();
    _cellsFocus.dispose();
    super.dispose();
  }

  /// Runs [change] on the cells, and drops what a paste said: it was about
  /// the clipboard, and the key has moved on since. Takes the keyboard back
  /// to the cells too, for a pad key pressed from the keyboard after Tab; a
  /// touch anywhere on the sheet does that already.
  void _edit(void Function() change) {
    _edits++;
    setState(() {
      _pasteMiss = null;
      change();
    });
    _cellsFocus.requestFocus();
  }

  /// Moves the cursor [by] cells, clamped to the ends.
  void _move(int by) => _edit(() => _cells.moveTo(_cells.cursor + by));

  /// Fills the cells from the clipboard, from the pad's Paste or Ctrl/Cmd+V.
  /// Takes the keyboard back to the cells as [_edit] does.
  void _pasteFromClipboard() {
    _cellsFocus.requestFocus();
    unawaited(
      guarded(
        '[KeyDict] paste a key',
        _paste,
        onFailure: (_) {
          if (mounted) setState(() => _pasteMiss = _PasteMiss.unreadable);
        },
      ),
    );
  }

  Future<void> _paste() async {
    final edits = _edits;
    String? text;
    var unreadable = false;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      // A paste the user refused on iOS comes back as no text, the same as
      // an empty clipboard; so does a read Android's engine could not finish.
      // hasStrings reads only what kind of thing the clipboard holds - no
      // prompt on iOS, no notice on Android - so it is what tells them apart.
      if (text == null) unreadable = await Clipboard.hasStrings();
    } on PlatformException catch (e, st) {
      LogService.caught(
        '[KeyDict] reading the clipboard failed: '
        '${LogService.describe(e, st)}',
      );
      unreadable = true;
    }
    // Anything done to the cells while the clipboard was read is newer than
    // it: the paste gives way.
    if (!mounted || edits != _edits) return;
    final key = text == null
        ? null
        : parseKeyInput(text, widget.kind.keyChars).key;
    setState(() {
      if (key != null) _cells.fill(key);
      _pasteMiss = key != null
          ? null
          : unreadable
          ? _PasteMiss.unreadable
          : _PasteMiss.noKey;
    });
  }

  /// Closes the sheet with the key, if it is one the list can take.
  ///
  /// Read from the cells or the field as they are now, not as they were last
  /// built: a hardware Enter can arrive in the same frame as the digit before
  /// it, before any rebuild has seen that digit.
  void _submit({required bool pad}) {
    final key = pad
        ? _cells.key
        : parseKeyInput(_field.text, widget.kind.keyChars).key;
    if (key != null && !widget.taken.contains(key)) {
      Navigator.of(context).pop((key: key, top: _top));
    }
  }

  /// A hardware keyboard on a phone or tablet types into the cells as the
  /// pad does.
  KeyEventResult _onKey(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final key = event.logicalKey;
    if (keyboard.isControlPressed || keyboard.isMetaPressed) {
      // Every other shortcut is left alone: Ctrl+A is not a digit.
      if (key != LogicalKeyboardKey.keyV) return KeyEventResult.ignored;
      // Once per press. Each read can raise the system's paste prompt or
      // notice, and a held key repeats.
      if (event is! KeyRepeatEvent) _pasteFromClipboard();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace) {
      _edit(_cells.backspace);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _move(-1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _move(1);
    } else if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      // A row up or down. Left to the framework, Down would move the
      // keyboard off the cells - in Edit onto Cancel, which the next Enter
      // would press.
      final row = KeyCellsView.perRow(_cells.length);
      _move(key == LogicalKeyboardKey.arrowUp ? -row : row);
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _submit(pad: true);
    } else {
      final value = int.tryParse(event.character ?? '', radix: 16);
      if (value == null || event.character!.length != 1) {
        return KeyEventResult.ignored;
      }
      _edit(() => _cells.type(value));
    }
    return KeyEventResult.handled;
  }

  /// The key as cells, with what is wrong with it - or the note about it -
  /// and how many digits it has under them.
  Widget _padInput({
    required String? error,
    required String? helper,
    required int digits,
  }) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final line = _line;
    return Focus(
      focusNode: _cellsFocus,
      autofocus: true,
      onKeyEvent: (_, event) => _onKey(event),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (line != null) ...[
            Text(
              l10n.keyDictsLineInFile(line),
              style: TextStyle(color: colors.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 8),
          ],
          KeyCellsView(
            cells: _cells,
            onTap: (cell) => _edit(() => _cells.moveTo(cell)),
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  error ?? helper ?? '',
                  style: TextStyle(
                    color: error != null ? colors.danger : colors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                l10n.keyDictsDigits(digits, widget.kind.keyChars),
                style: TextStyle(color: colors.textSecondary, fontSize: 12),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// The key as a text field, for a desktop's keyboard.
  Widget _fieldInput({
    required String? error,
    required String? helper,
    required int digits,
  }) {
    final colors = context.appColors;
    final l10n = context.l10n;
    return TextField(
      controller: _field,
      autofocus: true,
      autocorrect: false,
      enableSuggestions: false,
      textCapitalization: TextCapitalization.characters,
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) => _submit(pad: false),
      style: TextStyle(
        color: colors.textPrimary,
        fontFamily: 'monospace',
        fontFamilyFallback: const ['Courier New', 'monospace'],
        fontSize: 16,
      ),
      decoration: InputDecoration(
        labelText: l10n.keyDictsHexField,
        errorText: error,
        helperText: helper,
        helperMaxLines: 2,
        counterText: l10n.keyDictsDigits(digits, widget.kind.keyChars),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final total = widget.kind.keyChars;
    final pad = switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };

    final String? key;
    final int digits;
    final String? inputError;
    if (pad) {
      key = _cells.key;
      digits = _cells.filled;
      inputError = switch (_pasteMiss) {
        _PasteMiss.noKey => l10n.keyDictsClipboardNoKey(total),
        _PasteMiss.unreadable => l10n.keyDictsClipboardUnreadable,
        null => null,
      };
    } else {
      final parsed = parseKeyInput(_field.text, total);
      key = parsed.key;
      digits = parsed.digits.length;
      inputError = switch (parsed.problem) {
        KeyInputProblem.notHex => l10n.keyDictsNotHex,
        KeyInputProblem.tooLong => l10n.keyDictsTooLong(total),
        _ => null,
      };
    }
    final taken = key != null && widget.taken.contains(key);
    final ready = key != null && !taken;
    final error = inputError ?? (taken ? l10n.keyDictsAlreadyInUser : null);
    final helper = ready && widget.isBuiltIn(key)
        ? l10n.keyDictsWillBeAlsoSystem
        : null;

    final input = pad
        ? _padInput(error: error, helper: helper, digits: digits)
        : _fieldInput(error: error, helper: helper, digits: digits);

    // A touch anywhere on the sheet, its margins too, puts the keyboard back
    // on the cells. A tap takes no focus of its own, so after Tab the keyboard
    // would stay on a button - Cancel, in Edit - and the next Enter press it
    // rather than add or save the key.
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: pad ? (_) => _cellsFocus.requestFocus() : null,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          16,
          20,
          16 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          // A phone held sideways can be shorter than the sheet: a 32-digit
          // key always is, and on a 360 dp tall screen an 8- or 12-digit one
          // can be too.
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.editing
                      ? l10n.keyDictsEditTitle
                      : widget.kind == KeyDictKind.t5577
                      ? l10n.keyDictsAddPasswordTitle
                      : l10n.keyDictsAddKeyTitle,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                input,
                if (!widget.editing) ...[
                  const SizedBox(height: 12),
                  SegmentedButton<bool>(
                    segments: [
                      ButtonSegment(
                        value: true,
                        label: Text(l10n.keyDictsAtTop),
                      ),
                      ButtonSegment(
                        value: false,
                        label: Text(l10n.keyDictsAtBottom),
                      ),
                    ],
                    selected: {_top},
                    onSelectionChanged: (value) {
                      setState(() => _top = value.first);
                      // Chosen from the keyboard, as a pad key can be pressed:
                      // the keyboard goes back to the cells, where Enter adds.
                      if (pad) _cellsFocus.requestFocus();
                    },
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(l10n.commonCancel),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: ready ? () => _submit(pad: pad) : null,
                      child: Text(
                        widget.editing ? l10n.commonSave : l10n.keyDictsAdd,
                      ),
                    ),
                  ],
                ),
                if (pad) ...[
                  const SizedBox(height: 12),
                  Divider(height: 1, color: colors.divider),
                  const SizedBox(height: 8),
                  KeyPad(
                    onDigit: (value) => _edit(() => _cells.type(value)),
                    onMove: _move,
                    onBackspace: () => _edit(_cells.backspace),
                    onPaste: _pasteFromClipboard,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
