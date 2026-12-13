import 'dart:async';

import 'package:flutter/material.dart';

import '../../theme/theme.dart';

/// One key of an on-screen hex pad. It fills the width it is given, so a row
/// of them sits in [Expanded]s.
///
/// The hex editor's keypad and `HexPad` are both built from it, so the two
/// pads share a key's shape, colours and press feedback: a digit is raised
/// above the surface the pad sits on, an action is only outlined, so what
/// types and what moves or deletes read apart.
class HexPadKey extends StatefulWidget {
  /// A hex digit, [value] 0 to 15, printed upper-case.
  const HexPadKey.digit(
    int this.value, {
    super.key,
    required VoidCallback this.onPressed,
    this.fontFamily = 'monospace',
    this.fontSize = 15,
    this.height = 38,
  }) : assert(value >= 0 && value <= 15),
       icon = null,
       iconSize = null,
       tooltip = null,
       selected = false,
       repeats = false;

  /// An action drawn as [icon]. Greyed out while [onPressed] is null; filled
  /// with the accent while [selected], for a mode that is on. While held,
  /// one that [repeats] goes on pressing itself, as a phone keyboard's
  /// backspace does.
  const HexPadKey.action({
    super.key,
    required IconData this.icon,
    required String this.tooltip,
    required this.onPressed,
    this.selected = false,
    this.repeats = false,
    this.iconSize = 18,
    this.height = 38,
  }) : value = null,
       fontFamily = null,
       fontSize = null;

  final int? value;
  final IconData? icon;
  final double? iconSize;
  final String? tooltip;
  final VoidCallback? onPressed;
  final bool selected;
  final bool repeats;
  final String? fontFamily;
  final double? fontSize;
  final double height;

  /// How often a held key that [repeats] presses itself, once the hold is
  /// a long press.
  static const repeatEvery = Duration(milliseconds: 60);

  @override
  State<HexPadKey> createState() => _HexPadKeyState();
}

class _HexPadKeyState extends State<HexPadKey> {
  Timer? _repeat;

  @override
  void didUpdateWidget(HexPadKey old) {
    super.didUpdateWidget(old);
    // The hold's detector leaves with either, and a recognizer disposed
    // mid-hold reports no end: the repeat would outlive the finger.
    if (!widget.repeats || widget.onPressed == null) _release();
  }

  @override
  void dispose() {
    _repeat?.cancel();
    super.dispose();
  }

  void _hold() {
    widget.onPressed?.call();
    _repeat?.cancel();
    _repeat = Timer.periodic(
      HexPadKey.repeatEvery,
      (_) => widget.onPressed?.call(),
    );
  }

  void _release() {
    _repeat?.cancel();
    _repeat = null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final digit = widget.value;
    final onPressed = widget.onPressed;
    final shape = RoundedRectangleBorder(
      // Rounded in proportion: 8 on the hex editor's keys, 10 on the pad's.
      borderRadius: BorderRadius.circular((widget.height / 5).roundToDouble()),
      side: digit == null && !widget.selected
          ? BorderSide(color: colors.divider, width: 1.2)
          : BorderSide.none,
    );
    Widget button = Material(
      color: digit != null
          ? raisedOn(colors)
          : widget.selected
          ? colors.accent
          : Colors.transparent,
      shape: shape,
      child: InkWell(
        onTap: onPressed,
        customBorder: shape,
        child: Container(
          height: widget.height,
          alignment: Alignment.center,
          child: digit != null
              ? Text(
                  digit.toRadixString(16).toUpperCase(),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: widget.fontSize,
                    fontFamily: widget.fontFamily,
                    fontWeight: FontWeight.w600,
                  ),
                )
              : Icon(
                  widget.icon,
                  size: widget.iconSize,
                  color: onPressed == null
                      ? colors.textMuted
                      : widget.selected
                      ? colors.onAccent
                      : colors.textSecondary,
                ),
        ),
      ),
    );
    if (widget.repeats && onPressed != null) {
      // A tap presses once. A hold presses as it becomes a long press, then
      // on until the finger lifts.
      button = GestureDetector(
        onLongPressStart: (_) => _hold(),
        onLongPressEnd: (_) => _release(),
        onLongPressCancel: _release,
        child: button,
      );
    }
    final message = widget.tooltip;
    if (message != null) button = Tooltip(message: message, child: button);
    return button;
  }
}

/// A digit key's surface: a little of the text colour over the card the pad
/// sits on, so in the dark theme a key is lighter than the sheet and not a
/// hole in it.
Color raisedOn(QAppColors colors) => Color.alphaBlend(
  colors.textPrimary.withValues(alpha: colors.isDark ? 0.10 : 0.055),
  colors.card,
);
