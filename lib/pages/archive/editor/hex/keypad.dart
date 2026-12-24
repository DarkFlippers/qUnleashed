import 'package:flutter/material.dart';

import '../../../../components/hex_input/hex_pad_key.dart';
import '../../../../components/screen_recording.dart';
import '../../../../components/sensitive_surface.dart';
import '../../../../services/localization/l10n.dart';
import '../../../../theme/theme.dart';
import '../style.dart';
import 'document.dart';

/// On-screen hex pad, so bytes can be typed on a device without a keyboard.
///
/// While the screen is recorded the digits are typed on the phone's own
/// keyboard, in a field that takes the place of the pad's: `HexPad` has why.
/// The other keys stay, since where they are touched says nothing about a
/// byte.
class HexKeypad extends StatelessWidget with SensitiveSurface {
  const HexKeypad({
    super.key,
    required this.document,
    required this.digitFocus,
    required this.onClose,
    this.short = false,
  });

  final HexDocument document;

  /// The focus of the field that takes the digits' place.
  final FocusNode digitFocus;
  final VoidCallback onClose;

  /// Whether that field shares one row with the two keys there is no doing
  /// without, for want of height.
  final bool short;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return AnimatedBuilder(
      animation: document,
      builder: (context, _) {
        final insert = document.mode == HexEditMode.insert;
        final backspace = HexPadKey.action(
          icon: Icons.backspace_outlined,
          tooltip: l10n.hexBackspace,
          onPressed: document.backspace,
        );
        final close = HexPadKey.action(
          icon: Icons.keyboard_hide_rounded,
          tooltip: l10n.commonClose,
          onPressed: onClose,
        );
        final left = HexPadKey.action(
          icon: Icons.keyboard_arrow_left_rounded,
          tooltip: l10n.hexMoveLeft,
          onPressed: () => document.moveNibble(-1),
        );
        final up = HexPadKey.action(
          icon: Icons.keyboard_arrow_up_rounded,
          tooltip: l10n.hexMoveUp,
          onPressed: () => document.moveBy(-16),
        );
        final right = HexPadKey.action(
          icon: Icons.keyboard_arrow_right_rounded,
          tooltip: l10n.hexMoveRight,
          onPressed: () => document.moveNibble(1),
        );
        final down = HexPadKey.action(
          icon: Icons.keyboard_arrow_down_rounded,
          tooltip: l10n.hexMoveDown,
          onPressed: () => document.moveBy(16),
        );
        return Container(
          decoration: BoxDecoration(
            color: colors.card,
            border: Border(top: BorderSide(color: colors.divider, width: 1)),
          ),
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
          // The field keeps its place whatever is around it: the height goes as
          // the keyboard comes up, and a field built anew would close it.
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (ScreenRecording.of(context))
                Padding(
                  padding: EdgeInsets.fromLTRB(2, 2, 2, short ? 0 : 4),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 4,
                        child: _DigitField(focus: digitFocus, onDigit: _type),
                      ),
                      if (short) ...[
                        const SizedBox(width: 4),
                        Expanded(child: backspace),
                        const SizedBox(width: 4),
                        Expanded(child: close),
                      ],
                    ],
                  ),
                ),
              if (!short) ...[
                if (ScreenRecording.of(context))
                  _row([left, up, down, right])
                else ...[
                  _row([
                    for (var value = 0; value < 8; value++) _digit(value),
                    left,
                    up,
                  ]),
                  const SizedBox(height: 4),
                  _row([
                    for (var value = 8; value < 16; value++) _digit(value),
                    right,
                    down,
                  ]),
                ],
                const SizedBox(height: 4),
                _row([
                  backspace,
                  HexPadKey.action(
                    icon: Icons.delete_outline_rounded,
                    tooltip: l10n.hexDeleteByte,
                    onPressed: document.deleteForward,
                  ),
                  HexPadKey.action(
                    icon: insert
                        ? Icons.text_rotation_none_rounded
                        : Icons.edit_rounded,
                    tooltip: insert
                        ? l10n.hexInsertMode
                        : l10n.hexOverwriteMode,
                    selected: insert,
                    onPressed: () => document.mode = insert
                        ? HexEditMode.overwrite
                        : HexEditMode.insert,
                  ),
                  HexPadKey.action(
                    icon: Icons.undo_rounded,
                    tooltip: l10n.hexUndo,
                    onPressed: document.canUndo ? document.undo : null,
                  ),
                  HexPadKey.action(
                    icon: Icons.redo_rounded,
                    tooltip: l10n.hexRedo,
                    onPressed: document.canRedo ? document.redo : null,
                  ),
                  close,
                ]),
              ],
            ],
          ),
        );
      },
    );
  }

  /// [keys] in a row, each an equal share of its width.
  Widget _row(List<Widget> keys) => Row(
    children: [
      for (final key in keys)
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: key,
          ),
        ),
    ],
  );

  Widget _digit(int value) => HexPadKey.digit(
    value,
    fontFamily: kEditorFontFamily,
    onPressed: () => _type(value),
  );

  void _type(int value) {
    document.pane = HexPane.hex;
    document.inputNibble(value);
  }
}

/// Hands on each hex digit typed on the phone's keyboard and keeps none, so
/// it reads as empty: what was typed is in the table above.
class _DigitField extends StatefulWidget {
  const _DigitField({required this.focus, required this.onDigit});

  final FocusNode focus;
  final ValueChanged<int> onDigit;

  @override
  State<_DigitField> createState() => _DigitFieldState();
}

class _DigitFieldState extends State<_DigitField> {
  final _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  void _take(String text) {
    _typed.clear();
    // More than one when they were pasted.
    for (final character in text.split('')) {
      final digit = int.tryParse(character, radix: 16);
      if (digit != null) widget.onDigit(digit);
    }
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _typed,
    focusNode: widget.focus,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    // Letters and digits on one keyboard, and none of them held back in a
    // word being composed.
    keyboardType: TextInputType.visiblePassword,
    onChanged: _take,
    style: TextStyle(
      color: context.appColors.textPrimary,
      fontFamily: kEditorFontFamily,
    ),
    decoration: InputDecoration(
      isDense: true,
      hintText: context.l10n.keyDictsHexField,
    ),
  );
}
