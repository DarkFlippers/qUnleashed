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
/// On a phone the key is typed on a hex pad into one cell per digit, so it
/// cannot hold anything but hex or run past its length; see [KeyCells]. On a
/// desktop, which has a keyboard, it is a text field read by [parseKeyInput].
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
  late final _cells = KeyCells.from(widget.initial, widget.kind.keyChars);

  /// The bottom by default, where a list is added to; the top, tried first,
  /// is one tap away.
  bool _top = false;

  /// Set by a Paste that found no key on the clipboard, until the next press.
  bool _pasteFailed = false;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  /// Runs [change] on the cells, and drops what a failed Paste said: it was
  /// about the clipboard, and the key has moved on since.
  void _edit(void Function() change) => setState(() {
    _pasteFailed = false;
    change();
  });

  Future<void> _paste() async {
    String? text;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (e, st) {
      LogService.caught(
        '[KeyDict] reading the clipboard failed: '
        '${LogService.describe(e, st)}',
      );
    }
    if (!mounted) return;
    final key = text == null
        ? null
        : parseKeyInput(text, widget.kind.keyChars).key;
    setState(() {
      _pasteFailed = key == null;
      if (key != null) _cells.fill(key);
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
      unawaited(guarded('[KeyDict] paste a key', _paste));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace) {
      _edit(_cells.backspace);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _edit(() => _cells.moveTo(_cells.cursor - 1));
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _edit(() => _cells.moveTo(_cells.cursor + 1));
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
      inputError = _pasteFailed ? l10n.keyDictsClipboardNoKey(total) : null;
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

    final Widget input;
    if (pad) {
      // A line the Flipper misreads or skips cannot be put in the cells as it
      // is, so it stays in view while the key it should have been is typed.
      final line =
          widget.editing && parseKeyInput(widget.initial, total).key == null
          ? widget.initial
          : null;
      input = Focus(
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
                      color: error != null
                          ? colors.danger
                          : colors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  l10n.keyDictsDigits(digits, total),
                  style: TextStyle(color: colors.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ],
        ),
      );
    } else {
      input = TextField(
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
          counterText: l10n.keyDictsDigits(digits, total),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(
        // Scrolls only when it must: a 32-digit key and the pad together are
        // taller than a phone held sideways.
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
                    ButtonSegment(value: true, label: Text(l10n.keyDictsAtTop)),
                    ButtonSegment(
                      value: false,
                      label: Text(l10n.keyDictsAtBottom),
                    ),
                  ],
                  selected: {_top},
                  onSelectionChanged: (value) =>
                      setState(() => _top = value.first),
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
                  onMove: (by) =>
                      _edit(() => _cells.moveTo(_cells.cursor + by)),
                  onBackspace: () => _edit(_cells.backspace),
                  onPaste: () => guarded('[KeyDict] paste a key', _paste),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
