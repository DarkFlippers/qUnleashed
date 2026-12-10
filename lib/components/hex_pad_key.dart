import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// One key of an on-screen hex pad, for a [Row]: it takes an equal share of
/// the row's width.
///
/// The hex editor's keypad and the key dictionaries' key sheet are both built
/// from it, so the two pads look and press the same.
class HexPadKey extends StatelessWidget {
  /// A hex digit, [value] 0 to 15, printed upper-case.
  const HexPadKey.digit(
    int this.value, {
    super.key,
    required this.onPressed,
    this.fontFamily = 'monospace',
    this.height = 38,
  }) : icon = null,
       tooltip = null,
       selected = false;

  /// An action drawn as [icon]. Greyed out while [onPressed] is null; filled
  /// with the accent while [selected], for a mode that is on.
  const HexPadKey.action({
    super.key,
    required IconData this.icon,
    required String this.tooltip,
    required this.onPressed,
    this.selected = false,
    this.height = 38,
  }) : value = null,
       fontFamily = null;

  final int? value;
  final IconData? icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final bool selected;
  final String? fontFamily;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final digit = value;
    Widget key = InkWell(
      onTap: onPressed,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          color: selected ? colors.accent : colors.background,
        ),
        child: digit != null
            ? Text(
                digit.toRadixString(16).toUpperCase(),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 15,
                  fontFamily: fontFamily,
                  fontWeight: FontWeight.w600,
                ),
              )
            : Icon(
                icon,
                size: 18,
                color: onPressed == null
                    ? colors.textMuted
                    : selected
                    ? colors.onAccent
                    : colors.textSecondary,
              ),
      ),
    );
    final message = tooltip;
    if (message != null) key = Tooltip(message: message, child: key);
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: key,
      ),
    );
  }
}
