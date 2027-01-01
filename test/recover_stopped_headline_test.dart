import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/recover_controller.dart';
import 'package:qunleashed/pages/tools/mifare/recover_models.dart';
import 'package:qunleashed/pages/tools/mifare/recover_page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';
import 'package:qunleashed/theme/theme.dart';

import 'recover_controller_test.dart' show FakeUploadClient;
import 'recover_reader_keys_test.dart' show ReaderParts, buildRun, line;

/// What the summary says after a Stop, by when the Stop landed.
///
/// "Stopped before any key was attempted" is only true of a Stop that came
/// before the run planned its work. It used to show for every stopped run that
/// had found nothing new - including one stopped in the middle of an attack,
/// with that sector's row and "Stopped at 1 of 3 steps" right underneath it.
void main() {
  Future<RecoverController> runOnPage(
    WidgetTester tester, {
    void Function(RecoverController controller, FakeUploadClient client)?
    onRead,
    void Function(RecoverController controller)? onAttack,
  }) async {
    // Three sectors of one mixed line each: nothing cracks and nothing pairs,
    // so each is one step and nothing is found.
    late final ReaderParts parts;
    parts = buildRun([
      line(1, 2),
      line(3, 4, sector: 1),
      line(5, 6, sector: 2),
    ], onAttack: (_) => onAttack?.call(parts.controller));
    final ReaderParts(:controller, :client) = parts;
    client.onReadFrame = () => onRead?.call(controller, client);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: RecoverPage(client: client, controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      (controller.state as RecoverSaved).stopped,
      isTrue,
      reason: 'the case has to actually be a stopped run',
    );
    return controller;
  }

  testWidgets('a Stop during an attack does not claim none was attempted', (
    tester,
  ) async {
    final controller = await runOnPage(
      tester,
      onAttack: (controller) => controller.stop(),
    );

    expect(find.text(l10n.mfStoppedNothingYet), findsNothing);
    expect(find.text(l10n.mfNoNewKeys), findsOneWidget);
    expect(
      find.text(l10n.mfStoppedEarly(1, 3)),
      findsOneWidget,
      reason: 'the footnote is what says how far it got',
    );
    expect(controller.entries, hasLength(1));
  });

  testWidgets('a Stop during the download says nothing was attempted', (
    tester,
  ) async {
    final controller = await runOnPage(
      tester,
      onRead: (controller, client) {
        if (client.readPaths.last == pathNonceLog) controller.stop();
      },
    );

    expect(find.text(l10n.mfStoppedNothingYet), findsOneWidget);
    expect(controller.totalUnits, 0);
  });

  // The dictionaries are read after the logs and before the plan. A Stop
  // there used to plan the run anyway and then attack nothing - which, with
  // the headline going by the plan, would read "No new keys added" over
  // "Stopped at 0 of 3 steps".
  testWidgets('a Stop while the dictionaries load says nothing was attempted', (
    tester,
  ) async {
    final controller = await runOnPage(
      tester,
      onRead: (controller, client) {
        if (client.readPaths.last == mfClassicKeyDict.user) controller.stop();
      },
    );

    expect(find.text(l10n.mfStoppedNothingYet), findsOneWidget);
    expect(controller.totalUnits, 0);
    expect(controller.entries, isEmpty);
  });
}
