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
/// through while the page is out of sight, or a drawer is out over it.
///
/// **A page out of sight still has its [PopScope] on the route.** The shell
/// keeps every page it has shown mounted in an [IndexedStack], so Files, once
/// visited, went on refusing back from behind every other destination: back
/// on the device page walked Files up a folder nobody could see, and once
/// Files was at its root, popped the shell's route - the app's only one - and
/// took the app off the screen. The stack tells each child
/// whether it is the one shown, through [Visibility.of], and a page it hides
/// here neither refuses nor hears. Not hearing is the half that needs saying:
/// when any page on a route refuses, the route tells every page on it, the
/// ones that let the pop through included.
///
/// **A drawer closes on back through an entry on the route, and the route
/// asks its pages first.** `ModalRoute.popDisposition` returns "do not pop"
/// when any [PopScope] on it refuses, before it looks at the drawer's entry,
/// and every page on it then hears the back - the refusing ones as their own.
/// Files is kept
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
/// Only this widget depends on the drawer and on [Visibility.of], not the
/// page: [child] is the page's own, built before it, so a drawer coming and
/// going rebuilds only this.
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
  Widget build(BuildContext context) {
    final inSight = Visibility.of(context);
    return PopScope<Object?>(
      canPop: canPop || !inSight || DrawerOverPage.of(context),
      onPopInvokedWithResult: inSight ? onPopInvokedWithResult : null,
      child: child,
    );
  }
}
