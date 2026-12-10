import 'package:flutter/material.dart';

import '../../../components/hex_pad_key.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
import 'key_cells.dart';

/// [cells] as a grid of one cell per hex digit, in groups of four as the
/// page prints a key, with the cursor's cell outlined - none once the cursor
/// is past the last. A tap on a cell puts the cursor there.
class KeyCellsView extends StatelessWidget {
  const KeyCellsView({super.key, required this.cells, required this.onTap});

  final KeyCells cells;
  final ValueChanged<int> onTap;

  /// How many of [length] cells go in a row: a key of up to 12 digits on one
  /// line, a longer one - the 32-digit keys of MIFARE Plus, Ultralight C and
  /// Ultralight AES - in rows of 8. At 16 to a row a cell is about 15 dp wide
  /// on a 360 dp phone, too narrow to hit the digit meant.
  static int perRow(int length) => length <= 12 ? length : 8;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final perRow = KeyCellsView.perRow(cells.length);

    Widget cell(int index) {
      final digit = cells.digitAt(index);
      final atCursor = index == cells.cursor;
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1.5),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onTap(index),
            child: Container(
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: atCursor
                    ? colors.accent.withValues(alpha: 0.22)
                    : colors.background,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: atCursor ? colors.accent : Colors.transparent,
                  width: 1.5,
                ),
              ),
              child: Text(
                digit ?? '·',
                style: TextStyle(
                  color: digit == null ? colors.textMuted : colors.textPrimary,
                  fontFamily: 'monospace',
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      );
    }

    // One node for the whole key, read as its digits with a dot for each
    // empty cell. It does not say where the cursor is, and the cells are not
    // targets of their own.
    return Semantics(
      excludeSemantics: true,
      label: context.l10n.keyDictsHexField,
      value: [for (var i = 0; i < cells.length; i++) cells.digitAt(i) ?? '·']
          .join(),
      child: Column(
        children: [
          for (var start = 0; start < cells.length; start += perRow)
            Padding(
              padding: EdgeInsets.only(top: start == 0 ? 0 : 6),
              child: Row(
                children: [
                  for (
                    var i = start;
                    i < start + perRow && i < cells.length;
                    i++
                  ) ...[
                    if (i > start && i % 4 == 0) const SizedBox(width: 8),
                    cell(i),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// The hex pad under the cells: the sixteen digits, the cursor's two
/// arrows, backspace and paste - laid out like the hex editor's first two
/// rows, eight digits and then two actions in each.
class KeyPad extends StatelessWidget {
  const KeyPad({
    super.key,
    required this.onDigit,
    required this.onMove,
    required this.onBackspace,
    required this.onPaste,
  });

  final ValueChanged<int> onDigit;

  /// Called with -1 for the left arrow and 1 for the right one.
  final ValueChanged<int> onMove;
  final VoidCallback onBackspace;
  final VoidCallback onPaste;

  static const double _height = 44;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget digit(int value) => HexPadKey.digit(
      value,
      height: _height,
      onPressed: () => onDigit(value),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (var value = 0; value < 8; value++) digit(value),
            HexPadKey.action(
              icon: Icons.keyboard_arrow_left_rounded,
              tooltip: l10n.keyDictsPreviousDigit,
              height: _height,
              onPressed: () => onMove(-1),
            ),
            HexPadKey.action(
              icon: Icons.backspace_outlined,
              tooltip: l10n.keyDictsClearDigitBefore,
              height: _height,
              onPressed: onBackspace,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            for (var value = 8; value < 16; value++) digit(value),
            HexPadKey.action(
              icon: Icons.keyboard_arrow_right_rounded,
              tooltip: l10n.keyDictsNextDigit,
              height: _height,
              onPressed: () => onMove(1),
            ),
            HexPadKey.action(
              icon: Icons.content_paste_rounded,
              tooltip: l10n.keyDictsPaste,
              height: _height,
              onPressed: onPaste,
            ),
          ],
        ),
      ],
    );
  }
}
