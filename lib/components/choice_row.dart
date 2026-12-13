import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// One option in a list where exactly one is chosen: a title, a subtitle
/// under it, and a radio mark.
///
/// A radio, not a check circle: a check circle is the mark for a list where
/// any number can be chosen, and most pickers drew one until each stopped
/// drawing its own row. #472.
///
/// The row is the content only. Whatever holds it - a `GroupedCard`, a
/// dialog's `InkWell` - takes the tap, so this has no `onTap`.
///
/// It is marked as one option of a mutually exclusive group, chosen or not.
/// The mark is an [Icon], which says nothing to a screen reader, so before
/// this a picker read out its options and never which one was chosen. The
/// flags are the ones `RawRadio` sets, per platform: TalkBack reads `checked`
/// in a mutually exclusive group as a radio button, but VoiceOver on iOS reads
/// no value for such a node and takes its selected trait from `selected`
/// alone - so there the state goes in `selected` too, and an unchosen row says
/// so in a hint. `RawRadio` does the same on macOS, where the engine already
/// exposes `checked` as the radio's value, and so does this.
class ChoiceRow extends StatelessWidget {
  const ChoiceRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    this.badge,
    this.enabled = true,
  });

  final String title;

  /// Drawn whole, over as many lines as it takes. A cut value is #425's
  /// problem: the Flibler SDK-source picker's subtitles are index URLs, and a
  /// custom one on the same host as Unleashed's reads as Unleashed's once both
  /// are cut. The title still says which option is chosen, but not what it
  /// points at. #472.
  final String subtitle;

  final bool selected;

  /// Drawn between the text and the mark: the map page puts a key there for
  /// a provider that needs a key and has none yet.
  final Widget? badge;

  /// False while the list cannot be chosen from, as Flibler's and App
  /// updates' are while they are busy. Taking no tap then is the holder's to
  /// arrange; this draws the row faded, as the selectable tile in
  /// `pages/option/pages/widgets.dart` is, and announces it as disabled. An
  /// `InkWell` with no tap drops the action and says nothing of it, so without
  /// this a screen reader read the option like any other. #682.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final apple = switch (defaultTargetPlatform) {
      TargetPlatform.iOS || TargetPlatform.macOS => true,
      _ => false,
    };
    return Semantics(
      inMutuallyExclusiveGroup: true,
      enabled: enabled,
      checked: selected,
      selected: apple ? selected : null,
      hint: apple && !selected
          ? WidgetsLocalizations.of(context).radioButtonUnselectedLabel
          : null,
      child: Opacity(
        opacity: enabled ? 1 : 0.35,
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
      ),
    );
  }
}
