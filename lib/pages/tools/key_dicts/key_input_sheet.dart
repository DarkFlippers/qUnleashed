import 'package:flutter/material.dart';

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

  /// Top by default: a key somebody types in is usually one they already know
  /// opens something, which is the key worth trying first.
  bool _top = true;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final l10n = context.l10n;
    final total = widget.kind.keyChars;
    final parsed = parseKeyInput(_field.text, total);
    final key = parsed.key;
    final taken = key != null && widget.taken.contains(key);
    final ready = key != null && !taken;

    final String? error = switch (parsed.problem) {
      KeyInputProblem.notHex => l10n.keyDictsNotHex,
      KeyInputProblem.tooLong => l10n.keyDictsTooLong(total),
      _ when taken => l10n.keyDictsAlreadyInUser,
      _ => null,
    };
    final helper = key != null && !taken && widget.isBuiltIn(key)
        ? l10n.keyDictsWillBeAlsoSystem
        : null;

    void submit() {
      if (key != null && !taken) {
        Navigator.of(context).pop((key: key, top: _top));
      }
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(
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
            TextField(
              controller: _field,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => submit(),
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
                counterText: l10n.keyDictsDigits(parsed.digits.length, total),
              ),
            ),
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
                  onPressed: ready ? submit : null,
                  child: Text(
                    widget.editing ? l10n.commonSave : l10n.keyDictsAdd,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
