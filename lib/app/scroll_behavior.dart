import 'package:flutter/material.dart';

import '../components/screen_recording.dart';

/// Material's scrolling, without Android's stretch at the end of a list while
/// the screen is recorded.
///
/// The stretch is a fragment shader over the list's picture, so nothing in the
/// render tree knows that the content moved. The recorder asks the render tree
/// where each mask goes, and paints it where the text was before the stretch:
/// a pulled list of keys showed half of every key beside its mask. Seen in a
/// recording from 0.19.0. ADR 0013 §6.4.
///
/// A list that needs a behaviour of its own changes this one, with
/// `ScrollConfiguration.of(context).copyWith`, rather than starting from
/// Material's again. `test/scroll_behavior_test.dart` holds that.
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  /// The same indicator either way, deaf while recording, so that the switch
  /// in Settings does not rebuild every list in the app from nothing.
  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final indicator = super.buildOverscrollIndicator(context, child, details);
    if (indicator is! StretchingOverscrollIndicator) return indicator;
    return StretchingOverscrollIndicator(
      axisDirection: indicator.axisDirection,
      clipBehavior: indicator.clipBehavior,
      notificationPredicate: ScreenRecording.of(context)
          ? _ignored
          : indicator.notificationPredicate,
      child: child,
    );
  }

  static bool _ignored(ScrollNotification _) => false;
}
