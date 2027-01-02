import 'package:flutter/material.dart';

import '../../../components/hex_input/hex_cells_view.dart';
import '../../../components/hex_input/hex_input_controller.dart';
import '../../../components/hex_input/hex_pad.dart';
import '../../../services/key_dicts/key_dict_document.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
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
/// length; see `HexCells`. On a desktop, which has a keyboard, and on a phone
/// whose screen is being recorded, it is a text field read by [parseKeyInput].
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
  late final _cells = HexInputController(
    widget.kind.keyChars,
    initial: widget.initial,
    area: '[KeyDict]',
    focusLabel: 'key cells',
  );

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

  @override
  void initState() {
    super.initState();
    _cells.addListener(_changed);
  }

  @override
  void dispose() {
    _field.dispose();
    _cells.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  /// Closes the sheet with the key, if it is one the list can take.
  ///
  /// Read from the cells or the field as they are now, not as they were last
  /// built: a hardware Enter can arrive in the same frame as the digit before
  /// it, before any rebuild has seen that digit.
  void _submit({required bool pad}) {
    final key = pad
        ? _cells.value
        : parseKeyInput(_field.text, widget.kind.keyChars).key;
    if (key != null && !widget.taken.contains(key)) {
      Navigator.of(context).pop((key: key, top: _top));
    }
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
    return HexCellsKeyboard(
      controller: _cells,
      autofocus: true,
      onSubmit: () => _submit(pad: true),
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
          HexCellsView(controller: _cells, label: l10n.keyDictsHexField),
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

  /// The key as a text field, where [HexPad.replacesKeyboard] is false.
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
      enableIMEPersonalizedLearning: false,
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
        errorMaxLines: 3,
        helperText: helper,
        helperMaxLines: 3,
        counterText: l10n.keyDictsDigits(digits, widget.kind.keyChars),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final total = widget.kind.keyChars;
    final pad = HexPad.replacesKeyboard(context);

    final String? key;
    final int digits;
    final String? inputError;
    if (pad) {
      key = _cells.value;
      digits = _cells.cells.filled;
      inputError = switch (_cells.pasteMiss) {
        HexPasteMiss.noValue => l10n.keyDictsClipboardNoKey(total),
        HexPasteMiss.unreadable => l10n.keyDictsClipboardUnreadable,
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
      onPointerDown: pad ? (_) => _cells.focus.requestFocus() : null,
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
                      if (pad) _cells.focus.requestFocus();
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
                  HexPad(controller: _cells),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
