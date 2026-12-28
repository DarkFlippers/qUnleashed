import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/infrared/controller.dart';
import 'package:qunleashed/pages/tools/infrared/settings.dart';
import 'package:qunleashed/pages/tools/infrared/settings_dialog.dart';

import 'fake_app_client.dart';
import 'open_above.dart';
import 'pump_fresh.dart';

/// A library whose folder list comes from the network when a test lets it.
class _SlowLibrary extends IrLibController {
  _SlowLibrary() : super(client: FakeAppClient());

  final listed = Completer<void>();

  @override
  Future<void> updateSettings(IrLibSettings next) => listed.future;
}

/// Save loads the library with the new settings, and the dialog closes once
/// that is done.
void main() {
  late _SlowLibrary library;

  /// Changes a setting and taps Save.
  Future<void> save(WidgetTester tester) async {
    library = _SlowLibrary();
    addTearDown(library.dispose);
    await pumpFresh(tester, home: const Scaffold(body: Text('library')));
    unawaited(
      IrLibSettingsDialog.show(tester.element(find.text('library')), library),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'token');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.byType(IrLibSettingsDialog), findsOneWidget);
  }

  testWidgets('closes once the library is loaded', (tester) async {
    await save(tester);

    library.listed.complete();
    await tester.pumpAndSettle();
    expect(find.byType(IrLibSettingsDialog), findsNothing);
    expect(find.text('library'), findsOneWidget);
  });

  testWidgets('leaves a file alone that was opened over it meanwhile', (
    tester,
  ) async {
    await save(tester);
    await openFileAbove(tester);

    library.listed.complete();
    await tester.pumpAndSettle();
    expect(find.text('typed'), findsOneWidget);

    await closeTop(tester);
    expect(find.byType(IrLibSettingsDialog), findsNothing);
    expect(find.text('library'), findsOneWidget);
  });
}
