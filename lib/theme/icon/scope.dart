import 'package:flutter/widgets.dart';

import 'settings.dart';

/// Hands the icon switch to the Theme screen that draws it.
///
/// `SnowScope`'s shape and reason, for `IconSettings`: Settings is built
/// without arguments by the `AppRoute` registry
/// ([0006](../../../docs/adr/0006-navigation.md)), so the settings reach the
/// screen through an inherited widget rather than a parameter on every page
/// in between, and an `InheritedNotifier` so the switch redraws when it
/// moves.
///
/// Absent unless the composition root built the settings, which `main()` does
/// and a widget test usually does not - so the Theme screen takes [maybeOf]
/// and draws no switch without one.
class IconScope extends InheritedNotifier<IconSettings> {
  const IconScope({
    super.key,
    required IconSettings super.notifier,
    required super.child,
  });

  /// The settings, with a dependency on them; null with no scope above.
  static IconSettings? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<IconScope>()?.notifier;
}
