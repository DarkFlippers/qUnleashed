import 'package:flutter/material.dart';

import '../../../../components/hex_input/hex_pad_key.dart';
import '../../../../services/localization/l10n.dart';
import '../../../../theme/theme.dart';
import '../style.dart';
import 'document.dart';

/// On-screen hex pad, so bytes can be typed on a device without a keyboard.
class HexKeypad extends StatelessWidget {
  const HexKeypad({super.key, required this.document, required this.onClose});

  final HexDocument document;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return AnimatedBuilder(
      animation: document,
      builder: (context, _) {
        final insert = document.mode == HexEditMode.insert;
        return Container(
          decoration: BoxDecoration(
            color: colors.card,
            border: Border(top: BorderSide(color: colors.divider, width: 1)),
          ),
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  for (var value = 0; value < 8; value++) _slot(_digit(value)),
                  _slot(
                    HexPadKey.action(
                      icon: Icons.keyboard_arrow_left_rounded,
                      tooltip: l10n.hexMoveLeft,
                      onPressed: () => document.moveNibble(-1),
                    ),
                  ),
                  _slot(
                    HexPadKey.action(
                      icon: Icons.keyboard_arrow_up_rounded,
                      tooltip: l10n.hexMoveUp,
                      onPressed: () => document.moveBy(-16),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  for (var value = 8; value < 16; value++) _slot(_digit(value)),
                  _slot(
                    HexPadKey.action(
                      icon: Icons.keyboard_arrow_right_rounded,
                      tooltip: l10n.hexMoveRight,
                      onPressed: () => document.moveNibble(1),
                    ),
                  ),
                  _slot(
                    HexPadKey.action(
                      icon: Icons.keyboard_arrow_down_rounded,
                      tooltip: l10n.hexMoveDown,
                      onPressed: () => document.moveBy(16),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  _slot(
                    HexPadKey.action(
                      icon: Icons.backspace_outlined,
                      tooltip: l10n.hexBackspace,
                      onPressed: document.backspace,
                    ),
                  ),
                  _slot(
                    HexPadKey.action(
                      icon: Icons.delete_outline_rounded,
                      tooltip: l10n.hexDeleteByte,
                      onPressed: document.deleteForward,
                    ),
                  ),
                  _slot(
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
                  ),
                  _slot(
                    HexPadKey.action(
                      icon: Icons.undo_rounded,
                      tooltip: l10n.hexUndo,
                      onPressed: document.canUndo ? document.undo : null,
                    ),
                  ),
                  _slot(
                    HexPadKey.action(
                      icon: Icons.redo_rounded,
                      tooltip: l10n.hexRedo,
                      onPressed: document.canRedo ? document.redo : null,
                    ),
                  ),
                  _slot(
                    HexPadKey.action(
                      icon: Icons.keyboard_hide_rounded,
                      tooltip: l10n.commonClose,
                      onPressed: onClose,
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  /// [key] in a row: an equal share of its width.
  Widget _slot(Widget key) => Expanded(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: key,
    ),
  );

  Widget _digit(int value) => HexPadKey.digit(
    value,
    fontFamily: kEditorFontFamily,
    onPressed: () {
      document.pane = HexPane.hex;
      document.inputNibble(value);
    },
  );
}
