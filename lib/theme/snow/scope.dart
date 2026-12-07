import 'package:flutter/widgets.dart';

import 'settings.dart';

/// Hands the snow switch to the Theme screen that draws it.
///
/// The overlay does not need this - the app hands it the settings directly.
/// The Theme screen does, for `DiagnosticsScope`'s reason: Settings is built
/// without arguments by the `AppRoute` registry
/// ([0006](../../../docs/adr/0006-navigation.md)), and threading the settings
/// through it would mean a parameter on every page in between.
///
/// `AppUpdateScope`'s shape otherwise: built once at the composition root
/// and handed down rather than reached for through a static
/// ([0002](../../../docs/adr/0002-dependencies-are-passed-in.md)), mounted in
/// `MaterialApp.builder` so a pushed route is inside it, and an
/// `InheritedNotifier` so the switch redraws when it moves.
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
