import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// One option in a list where exactly one is chosen: a title, a line under
/// it, and a radio mark.
///
/// Each picker used to draw its own: the language, theme, apps, Flibler, map
/// and app-update settings and the firmware card's dialog. Six of those seven
/// drew a check circle, which is the mark for a list where any number can be
/// chosen; the firmware card's alone drew the radio this draws. #472.
///
/// The row is the content only. Whatever holds it - a `GroupedCard`, a
/// dialog's `InkWell` - takes the tap, so this has no `onTap`.
///
/// It is announced as one of a group, checked or not. The mark is an [Icon],
/// which says nothing to a screen reader, so without that a picker read out
/// its options and never which one was chosen.
class ChoiceRow extends StatelessWidget {
  const ChoiceRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    this.badge,
  });

  final String title;

  /// Drawn whole, over as many lines as it takes: two values that share a
  /// prefix - two tile URLs, two release channels - read as one once both
  /// are cut, and the user cannot tell which is chosen. #425, #472.
  final String subtitle;

  final bool selected;

  /// Drawn between the text and the mark: the map page puts a key there for
  /// a provider that needs one.
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    height: 1.2,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 12,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
          if (badge case final badge?)
            Padding(padding: const EdgeInsets.only(left: 8), child: badge),
          const SizedBox(width: 8),
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              size: 22,
              color: selected ? colors.accent : colors.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}
