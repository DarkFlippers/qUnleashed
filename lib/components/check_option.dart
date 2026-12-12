import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// A box to tick and its label, the label taking the tap too.
class CheckOption extends StatelessWidget {
  const CheckOption({
    super.key,
    required this.value,
    required this.label,
    required this.onChanged,
    this.color,
  });

  final bool value;
  final String label;
  final ValueChanged<bool> onChanged;

  /// The label's; the page's text colour when null.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return InkWell(
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Checkbox(
              value: value,
              activeColor: colors.accent,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onChanged: (v) => onChanged(v ?? false),
            ),
            Text(
              label,
              style: TextStyle(
                color: color ?? colors.textPrimary,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
