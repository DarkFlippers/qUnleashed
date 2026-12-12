// The storage prompt reads the permission record once, without subscribing
// the page that offered it.
//
// #475: `_promptStorageAccess` read the record with `PermissionScope.maybeOf`,
// from a tap handler. That registers the element whose context the handler was
// given - the host page, not the notice - and the dependency lasts for the
// element's life, so the archive overview, Settings → Storage and the IR
// library each rebuilt on every permission change from the first tap on.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/dialogs/storage_permission.dart';
import 'package:qunleashed/services/permissions/center.dart';
import 'package:qunleashed/services/permissions/permission.dart';
import 'package:qunleashed/services/permissions/scope.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A page offering the prompt, counting its own builds.
Widget _host({PermissionCenter? center, required void Function() onBuild}) {
  final page = Builder(
    builder: (context) {
      onBuild();
      return Scaffold(
        body: TextButton(
          onPressed: () => promptStorageAccess(context),
          child: const Text('Grant'),
        ),
      );
    },
  );
  return MaterialApp(
    theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
    home: center == null
        ? page
        : PermissionScope(notifier: center, child: page),
  );
}

/// Opens the explainer and closes it without an answer, which returns before
/// anything is asked of the platform. The record is read before the explainer
/// opens, so by the time it is up the read has happened.
Future<void> _openAndDismiss(WidgetTester tester) async {
  await tester.tap(find.text('Grant'));
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
  await tester.tapAt(const Offset(4, 4));
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsNothing);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  testWidgets('the page that offered the prompt does not rebuild when the '
      'record changes', (tester) async {
    final center = PermissionCenter();
    addTearDown(center.dispose);
    var builds = 0;
    await tester.pumpWidget(_host(center: center, onBuild: () => builds++));
    await _openAndDismiss(tester);

    final before = builds;
    center.record(AppPermission.storage, PermissionOutcome.denied);
    await tester.pump();

    expect(
      builds,
      before,
      reason:
          'a listening read from the handler subscribes the host page to '
          'every later change of the record',
    );
  });

  testWidgets('outside a scope the prompt still opens', (tester) async {
    // A dialog under a bare MaterialApp, as widget tests mount them: no record
    // is not a wiring mistake here, and the prompt must not throw on it.
    await tester.pumpWidget(_host(onBuild: () {}));
    await _openAndDismiss(tester);

    expect(tester.takeException(), isNull);
  });
}
