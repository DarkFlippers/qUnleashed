import 'package:flutter/material.dart';

import '../theme/theme.dart';
import 'sensitive_surface.dart';

/// Bytes as hex, a slot each, filling as they come: the slots still empty
/// show what is left to type.
///
/// For a value of fixed length typed one character at a time, such as a UID.
/// Screen readers hear the bytes there are, not the slots.
class HexSlots extends StatelessWidget with SensitiveSurface {
  const HexSlots({
    super.key,
    required this.digits,
    required this.bytes,
    this.size = 30,
  });

  /// The hex digits there are, no separators; past `bytes * 2` ignored.
  final String digits;

  /// How many slots.
  final int bytes;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final hex = digits.toUpperCase();
    final style = TextStyle(
      fontFamily: 'monospace',
      fontSize: size,
      height: 1.1,
      fontWeight: FontWeight.w600,
      color: colors.textPrimary,
    );
    final empty = style.copyWith(color: colors.textMuted);
    final filled = [
      for (var i = 0; i < hex.length && i < bytes * 2; i += 2)
        hex.substring(i, i + 2 <= hex.length ? i + 2 : hex.length),
    ];
    return Semantics(
      label: filled.join(' '),
      child: ExcludeSemantics(
        child: Wrap(
          spacing: size * 0.55,
          runSpacing: size * 0.3,
          children: [
            for (var i = 0; i < bytes; i++)
              Text.rich(
                TextSpan(
                  children: switch (i < filled.length ? filled[i] : '') {
                    final byte when byte.length == 2 => [
                      TextSpan(text: byte, style: style),
                    ],
                    final half when half.length == 1 => [
                      TextSpan(text: half, style: style),
                      TextSpan(text: '_', style: empty),
                    ],
                    _ => [TextSpan(text: '__', style: empty)],
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
