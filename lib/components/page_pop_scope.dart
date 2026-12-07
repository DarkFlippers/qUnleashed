import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Whether a drawer is out over the pages below this, which the system back
/// should close before any of them hears it.
///
/// Provided by the shell's scaffold, whose side bar opens one on a wide
/// window too narrow for the bar's names. Absent means no drawer.
class DrawerOverPage extends InheritedNotifier<ValueListenable<bool>> {
  const DrawerOverPage({
    super.key,
    required ValueListenable<bool> open,
    required super.child,
  }) : super(notifier: open);

  /// Registers a dependency, so the caller rebuilds when the drawer comes out
  /// or goes away.
  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<DrawerOverPage>()
          ?.notifier
          ?.value ??
      false;
}

/// A [PopScope] for a page in the shell's own route that refuses back for a
/// reason of its own - a folder to walk up, a selection to clear - and lets it
/// through while a drawer is out over it.
///
/// **A drawer closes on back through an entry on the route, and the route
/// asks its pages first.** `ModalRoute.popDisposition` returns "do not pop"
/// when any [PopScope] on it refuses, before it looks at the drawer's entry,
/// and every refusing page then hears the back as its own. Files is kept
/// mounted in the shell's stack once visited, so on a phone held sideways back
/// walked it up a folder a press behind an open drawer, and closed the drawer
/// only once Files reached its root.
///
/// While [DrawerOverPage] says a drawer is out this one does not refuse, and
/// provided nothing else on the route does, the route pops the drawer's entry
/// instead. A pop handled that way never reaches [onPopInvokedWithResult] - so
/// the page hears nothing at all. Every page in the shell's route that
/// refuses back has to use this for that to hold.
/// Escape on a desktop never had the problem: it closes the drawer through
/// the scaffold, not through the route.
///
/// Only this widget rebuilds when the drawer comes and goes, not the page:
/// [child] is the page's own, built before it.
class PagePopScope extends StatelessWidget {
  const PagePopScope({
    super.key,
    required this.canPop,
    required this.onPopInvokedWithResult,
    required this.child,
  });

  final bool canPop;
  final PopInvokedWithResultCallback<Object?> onPopInvokedWithResult;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: canPop || DrawerOverPage.of(context),
    onPopInvokedWithResult: onPopInvokedWithResult,
    child: child,
  );
}
