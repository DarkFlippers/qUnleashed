import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_api.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_models.dart';
import 'package:qunleashed/pages/tools/mifare/mfkey32_recoverer.dart';
import 'package:qunleashed/pages/tools/mifare/recover_controller.dart';
import 'package:qunleashed/pages/tools/mifare/recover_models.dart';
import 'package:qunleashed/pages/tools/mifare/recover_page.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/storage/key_dict_storage.dart';
import 'package:qunleashed/theme/theme.dart';

import 'recover_controller_test.dart'
    show FakeKnownKeys, FakeReaderApi, FakeTagApi, FakeUploadClient;

/// What the summary says after a Stop, by when the Stop landed.
///
/// "Stopped before any key was attempted" is only true of a Stop that came
/// before the run planned its work. It used to show for every stopped run that
/// had found nothing new - including one stopped in the middle of an attack,
/// with that sector's row and "Stopped at 1 of 3 steps" right underneath it.
void main() {
  const log =
      'Sec 0 key A cuid 11111111 nt0 00000001 nr0 00000002 ar0 00000003 '
      'nt1 00000004 nr1 00000005 ar1 00000006\n'
      'Sec 1 key A cuid 11111111 nt0 00000011 nr0 00000012 ar0 00000013 '
      'nt1 00000014 nr1 00000015 ar1 00000016\n'
      'Sec 2 key A cuid 11111111 nt0 00000021 nr0 00000022 ar0 00000023 '
      'nt1 00000024 nr1 00000025 ar1 00000026\n';

  Future<RecoverController> runOnPage(
    WidgetTester tester, {
    void Function(RecoverController controller, FakeUploadClient client)?
    onRead,
    void Function(RecoverController controller)? onAttack,
  }) async {
    final client = FakeUploadClient(
      '',
      byPath: {pathNonceLog: log, mfClassicKeyDict.user: ''},
    );
    late final RecoverController controller;
    controller = RecoverController(
      client: client,
      mfApi: FakeReaderApi(exists: true),
      nestedApi: FakeTagApi(),
      mfRecoverer: _Attack(() => onAttack?.call(controller)),
      knownKeyFilter: (_) => FakeKnownKeys(),
    );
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

/// An attack that finds nothing, calling [onAttack] first.
class _Attack implements MfKey32Recoverer {
  _Attack(this.onAttack);

  final void Function() onAttack;

  @override
  Future<BigInt?> bruteforceKey(MfKey32Nonce n) async {
    onAttack();
    return null;
  }
}
