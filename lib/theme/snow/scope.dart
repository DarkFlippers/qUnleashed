import 'package:flutter/widgets.dart';

import 'settings.dart';

/// Hands the snow switch to the overlay that draws the snow and to the Theme
/// screen that draws the switch.
///
/// `AppUpdateScope`'s shape and for its reasons: built once at the
/// composition root and handed down rather than reached for through a static
/// ([0002](../../../docs/adr/0002-dependencies-are-passed-in.md)), mounted in
/// `MaterialApp.builder` so a pushed route is inside it, and an
/// `InheritedNotifier` so a reader redraws when the switch moves.
///
/// Absent unless the composition root built the settings, which `main()` does
/// and a widget test usually does not - so the Theme screen takes [maybeOf]
/// and draws no switch without one.
class SnowScope extends InheritedNotifier<SnowSettings> {
  const SnowScope({
    super.key,
    required SnowSettings super.notifier,
    required super.child,
  });

  /// The settings, with a dependency on them; null with no scope above.
  static SnowSettings? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SnowScope>()?.notifier;
}
