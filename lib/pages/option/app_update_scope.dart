import 'package:flutter/widgets.dart';

import '../../services/app_update/controller.dart';

/// Hands the app's update controller to the surfaces that draw it: the
/// Settings tile and page, and the desktop rail's badge.
///
/// [DiagnosticsScope]'s shape and for its reasons: built once at the
/// composition root and handed down rather than reached for through a static
/// ([0002](../../../docs/adr/0002-dependencies-are-passed-in.md)), mounted in
/// `MaterialApp.builder` so a pushed route is inside it, and an
/// `InheritedNotifier` so a reader redraws when a check finishes.
///
/// Absent unless the composition root built a controller, which `main()` does
/// and a widget test usually does not - so every reader takes [maybeOf] and
/// draws nothing without one, rather than a test reaching the network.
class AppUpdateScope extends InheritedNotifier<AppUpdateController> {
  const AppUpdateScope({
    super.key,
    required AppUpdateController super.notifier,
    required super.child,
  });

  /// The controller, with a dependency on it; null with no scope above.
  static AppUpdateController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppUpdateScope>()?.notifier;
}
