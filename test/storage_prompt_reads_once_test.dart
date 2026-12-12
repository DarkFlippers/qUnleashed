// The storage prompt leaves the page that offered it unsubscribed from the
// permission record.
//
// #475: `_promptStorageAccess` read the record with `PermissionScope.maybeOf`,
// from a tap handler, to record the answer a second time. That registers the
// element whose context the handler was given - the host page, not the notice
// - and the dependency lasts for the element's life, so the archive overview,
// Settings → Storage and the IR library each rebuilt on every later change of
// the record once "Grant access" had been tapped. (The IR settings dialog is
// left out: it reads the record from its own `build`, so it depends on it
// anyway.) The answer reaches the record through the sink `_initCore`
// installs, so the prompt no longer reads the scope at all.
//
// Both ways out of the explainer are covered, because a read can sit on
// either: "Not now" returns at once, and "Continue" asks. On the host the ask
// answers `unavailable` before any plugin call, so neither path touches a
// platform channel.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/dialogs/storage_permission.dart';
import 'package:qunleashed/services/permissions/center.dart';
import 'package:qunleashed/services/permissions/permission.dart';
import 'package:qunleashed/services/permissions/scope.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A page offering the prompt below the scope, counting its own builds.
Widget _host(PermissionCenter center, void Function() onBuild) => MaterialApp(
  theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
  home: PermissionScope(
    notifier: center,
    child: Builder(
      builder: (context) {
        onBuild();
        return Scaffold(
          body: TextButton(
            onPressed: () => promptStorageAccess(context),
            child: const Text('Grant'),
          ),
        );
      },
    ),
  ),
);

/// Runs the prompt to its end through the explainer button [leave] finds, then
/// changes the record and answers whether the host page rebuilt for it.
Future<bool> _hostRebuildsAfter(WidgetTester tester, Finder leave) async {
  final center = PermissionCenter();
  addTearDown(center.dispose);
  var builds = 0;
  await tester.pumpWidget(_host(center, () => builds++));

  await tester.tap(find.text('Grant'));
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
  await tester.tap(leave);
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsNothing);

  final before = builds;
  center.record(AppPermission.storage, PermissionOutcome.denied);
  await tester.pump();
  return builds != before;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  testWidgets('"Not now" leaves the page unsubscribed', (tester) async {
    expect(
      await _hostRebuildsAfter(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextButton),
        ),
      ),
      isFalse,
      reason:
          'a listening read from the handler subscribes the host page to '
          'every later change of the record',
    );
  });

  testWidgets('"Continue" leaves the page unsubscribed', (tester) async {
    expect(
      await _hostRebuildsAfter(tester, find.byType(FilledButton)),
      isFalse,
      reason:
          'the ask path is where the answer used to be recorded a second '
          'time, through a listening read',
    );
  });
}
