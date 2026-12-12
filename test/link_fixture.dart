// What the `LinkService` tests share, in one place.
//
// Shared rather than copied, because a copy fails in a way no single file
// shows. A number written out in five files has no path back to what it was
// derived from: raise the debounce below and five files go flaky at once,
// with nothing in any of them that names it. #468.
import 'package:qunleashed/services/connection/link_service.dart';

/// Lets [LinkService]'s reconcile debounce run out, and the reconcile behind
/// it.
///
/// [LinkService.usbDebounce] and 150 ms for the reconcile itself, which
/// awaits the settings, the USB enumeration and whatever the fake's dial
/// does. Less than a second debounce, so a reconcile that one schedules again
/// has not run yet when this returns - 'gets its turn once the cable has
/// refused' in `link_autoconnect_test.dart` relies on exactly that.
///
/// A real delay, not a fake clock's. A `testWidgets` body calls this inside
/// `WidgetTester.runAsync`, as `auto_connect_hint_test.dart` does, because the
/// debounce is a real `Timer` the fake clock never reaches.
Future<void> settle() => Future<void>.delayed(
  LinkService.usbDebounce + const Duration(milliseconds: 150),
);
