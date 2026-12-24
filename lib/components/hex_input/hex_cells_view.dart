import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/theme.dart';
import '../sensitive_surface.dart';
import 'hex_input_controller.dart';

/// [controller]'s cells as a grid of one cell per hex digit, in groups of
/// [group] - four, as the key dictionaries print a key; two, the bytes of a
/// UID - with the cursor's cell outlined, none once the cursor is past the
/// last. A tap on a cell puts the cursor there, and calls [onTap].
class HexCellsView extends StatelessWidget with SensitiveSurface {
  const HexCellsView({
    super.key,
    required this.controller,
    required this.label,
    this.group = 4,
    this.fill,
    this.onTap,
  }) : assert(group > 0);

  final HexInputController controller;

  /// What a screen reader calls the value.
  final String label;
  final int group;

  /// The surface of every cell but the cursor's. Null is the app's
  /// background, which stands out on a sheet's card; a page, being that
  /// background, passes its card.
  final Color? fill;
  final VoidCallback? onTap;

  /// How many of [length] cells go in a row: a value of up to 12 digits on
  /// one line, a longer one - the 32-digit keys of MIFARE Plus, Ultralight C
  /// and Ultralight AES, a 7-byte UID - in rows of 8. At 16 to a row a cell
  /// is about 15 dp wide on a 360 dp phone, too narrow to hit the digit
  /// meant.
  static int perRow(int length) => length <= 12 ? length : 8;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => _cells(context),
  );

  Widget _cells(BuildContext context) {
    final colors = context.appColors;
    final cells = controller.cells;
    final perRow = HexCellsView.perRow(cells.length);

    Widget cell(int index) {
      final digit = cells.digitAt(index);
      final atCursor = index == cells.cursor;
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1.5),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              controller.moveTo(index);
              onTap?.call();
            },
            child: Container(
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: atCursor
                    ? colors.accent.withValues(alpha: 0.22)
                    : fill ?? colors.background,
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

    // One node for the whole value, read as its digits with a dot for each
    // empty cell. It does not say where the cursor is, and the cells are not
    // targets of their own: with [onTap], a screen reader's double tap is a
    // tap at the cursor, which may otherwise land between two cells.
    final tap = onTap;
    return Semantics(
      excludeSemantics: true,
      label: label,
      button: tap != null,
      onTap: tap == null
          ? null
          : () {
              controller.moveTo(cells.cursor);
              tap();
            },
      value: [for (var i = 0; i < cells.length; i++) cells.digitAt(i) ?? '·']
          .join(),
      child: Column(
        children: [
          for (var start = 0; start < cells.length; start += perRow)
            Padding(
              padding: EdgeInsets.only(top: start == 0 ? 0 : 6),
              child: Row(
                children: [
                  for (var i = start; i < start + perRow; i++) ...[
                    if (i > start && i % group == 0) const SizedBox(width: 8),
                    // A short last row keeps the columns of the rows above.
                    if (i < cells.length)
                      cell(i)
                    else
                      const Expanded(child: SizedBox.shrink()),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Gives [controller]'s cells the keyboard: [child], the cells and what goes
/// with them, takes its focus, and a hardware keyboard on a phone or tablet
/// types into the cells as the pad does. Enter calls [onSubmit].
///
/// It hears the keys of anything focused inside [child] too, so [child]
/// holds nothing that takes focus of its own: a button in it would have its
/// Enter taken for [onSubmit].
class HexCellsKeyboard extends StatelessWidget {
  const HexCellsKeyboard({
    super.key,
    required this.controller,
    required this.child,
    this.onSubmit,
    this.autofocus = false,
  });

  final HexInputController controller;
  final Widget child;
  final VoidCallback? onSubmit;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: controller.focus,
    autofocus: autofocus,
    onKeyEvent: (_, event) => _onKey(event),
    child: child,
  );

  KeyEventResult _onKey(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final key = event.logicalKey;
    if (keyboard.isControlPressed || keyboard.isMetaPressed) {
      // Every other shortcut is left alone: Ctrl+A is not a digit.
      if (key != LogicalKeyboardKey.keyV) return KeyEventResult.ignored;
      // Once per press. Each read can raise the system's paste prompt or
      // notice, and a held key repeats.
      if (event is! KeyRepeatEvent) controller.paste();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace) {
      controller.backspace();
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      controller.move(-1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      controller.move(1);
    } else if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      // A row up or down. Left to the framework, Down would move the
      // keyboard off the cells - in a sheet's Edit onto Cancel, which the
      // next Enter would press.
      final row = HexCellsView.perRow(controller.cells.length);
      controller.move(key == LogicalKeyboardKey.arrowUp ? -row : row);
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      onSubmit?.call();
    } else {
      final value = int.tryParse(event.character ?? '', radix: 16);
      if (value == null || event.character!.length != 1) {
        return KeyEventResult.ignored;
      }
      controller.type(value);
    }
    return KeyEventResult.handled;
  }
}
