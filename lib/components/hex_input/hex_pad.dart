import 'package:flutter/material.dart';

import '../../services/localization/l10n.dart';
import 'hex_input_controller.dart';
import 'hex_pad_key.dart';

/// The hex pad that types into [controller]'s cells: the sixteen digits, the
/// cursor's two arrows, backspace and paste.
///
/// On a phone held upright it is four rows of four digits - 0-3, 4-7, 8-B,
/// C-F, so where a digit is follows from its value - beside a column of the
/// four actions; each key is then about 57 × 52 dp on a 360 dp phone. Ten
/// keys to a row, the way the hex editor's pad is laid out, they were 28 dp
/// wide there, under the 48 dp a finger needs. From [wideFrom] - a phone held
/// sideways, a tablet - two rows of ten are that wide anyway, and half as
/// tall.
class HexPad extends StatelessWidget {
  const HexPad({super.key, required this.controller});

  final HexInputController controller;

  static const double _gap = 6;
  static const double _keyHeight = 52;

  /// The width from which two rows of ten keys are each at least as wide as
  /// they are tall.
  static const double wideFrom = 10 * _keyHeight + 9 * _gap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget digit(int value) => HexPadKey.digit(
      value,
      height: _keyHeight,
      fontSize: 22,
      onPressed: () => controller.type(value),
    );
    final back = HexPadKey.action(
      icon: Icons.backspace_outlined,
      tooltip: l10n.keyDictsClearDigitBefore,
      height: _keyHeight,
      iconSize: 24,
      repeats: true,
      onPressed: controller.backspace,
    );
    final left = HexPadKey.action(
      icon: Icons.arrow_back_rounded,
      tooltip: l10n.keyDictsPreviousDigit,
      height: _keyHeight,
      iconSize: 24,
      onPressed: () => controller.move(-1),
    );
    final right = HexPadKey.action(
      icon: Icons.arrow_forward_rounded,
      tooltip: l10n.keyDictsNextDigit,
      height: _keyHeight,
      iconSize: 24,
      onPressed: () => controller.move(1),
    );
    final paste = HexPadKey.action(
      icon: Icons.content_paste_rounded,
      tooltip: l10n.keyDictsPaste,
      height: _keyHeight,
      iconSize: 24,
      onPressed: controller.paste,
    );
    Widget row(List<Widget> keys) => Row(
      spacing: _gap,
      children: [for (final key in keys) Expanded(child: key)],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= wideFrom) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            spacing: _gap,
            children: [
              row([for (var v = 0; v < 8; v++) digit(v), left, back]),
              row([for (var v = 8; v < 16; v++) digit(v), right, paste]),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 4,
              child: Column(
                spacing: _gap,
                children: [
                  for (var r = 0; r < 16; r += 4)
                    row([for (var v = r; v < r + 4; v++) digit(v)]),
                ],
              ),
            ),
            // Wider than the gaps between keys: the actions are a column of
            // their own, not a fifth digit.
            const SizedBox(width: 2 * _gap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: _gap,
                children: [back, left, right, paste],
              ),
            ),
          ],
        );
      },
    );
  }
}
