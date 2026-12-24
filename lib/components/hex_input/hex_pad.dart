import 'package:flutter/material.dart';

import '../../services/localization/l10n.dart';
import '../../theme/theme.dart';
import '../screen_recording.dart';
import '../sensitive_surface.dart';
import 'hex_input_controller.dart';
import 'hex_pad_key.dart';

/// The hex pad that types into [controller]'s cells: the sixteen digits, the
/// cursor's two arrows, backspace and paste.
///
/// On a phone held upright it is four rows of four digits - 0-3, 4-7, 8-B,
/// C-F, so where a digit is follows from its value - beside a column of the
/// four actions; each key is then about 57 × 52 dp on a 360 dp phone. Ten to
/// a row, as the hex editor has them, a key there is under 32 dp wide, short
/// of the 48 dp a finger needs. From [wideFrom] - a phone held sideways, a
/// tablet - ten to a row are 52 dp square, in half the height.
///
/// Masked in a screen recording, because a pressed key lights up, and not
/// offered at all while one is made: see [replacesKeyboard].
class HexPad extends StatelessWidget with SensitiveSurface {
  const HexPad({super.key, required this.controller});

  final HexInputController controller;

  static const double _gap = 6;
  static const double _keyHeight = 52;

  /// The width from which two rows of ten keys are each at least as wide as
  /// they are tall.
  static const double wideFrom = 10 * _keyHeight + 9 * _gap;

  /// Android and iOS type hex on the pad; a desktop, its keyboard to hand, in
  /// a text field.
  ///
  /// So do Android and iOS while the screen is recorded. A recording holds
  /// where every touch on the app landed, and the pad's keys never move, so
  /// the touches spell the key out with the pad masked. The phone's own
  /// keyboard is not a part of the app's window, and its touches are not in
  /// the recording. ADR 0013 §6.4.
  static bool replacesKeyboard(BuildContext context) =>
      switch (Theme.of(context).platform) {
        TargetPlatform.android ||
        TargetPlatform.iOS => !ScreenRecording.of(context),
        _ => false,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget digit(int value) => HexPadKey.digit(
      value,
      height: _keyHeight,
      fontSize: 22,
      onPressed: () => controller.type(value),
    );
    Widget action(
      IconData icon,
      String tooltip,
      VoidCallback onPressed, {
      bool repeats = false,
    }) => HexPadKey.action(
      icon: icon,
      tooltip: tooltip,
      height: _keyHeight,
      iconSize: 24,
      repeats: repeats,
      onPressed: onPressed,
    );
    final back = action(
      Icons.backspace_outlined,
      l10n.keyDictsClearDigitBefore,
      controller.backspace,
      repeats: true,
    );
    final left = action(
      Icons.arrow_back_rounded,
      l10n.keyDictsPreviousDigit,
      () => controller.move(-1),
    );
    final right = action(
      Icons.arrow_forward_rounded,
      l10n.keyDictsNextDigit,
      () => controller.move(1),
    );
    final paste = action(
      Icons.content_paste_rounded,
      l10n.keyDictsPaste,
      controller.paste,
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

/// [HexPad] docked at the bottom of a page, as a keyboard is.
class HexPadDock extends StatelessWidget {
  const HexPadDock({super.key, required this.controller});

  final HexInputController controller;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.card,
        border: Border(top: BorderSide(color: colors.divider)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Center(
            // On a tablet, keys a finger reaches without crossing the screen.
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: HexPad(controller: controller),
            ),
          ),
        ),
      ),
    );
  }
}
