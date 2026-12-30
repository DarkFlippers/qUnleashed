import 'package:flipperlib/flipperlib.dart'
    show FlipperRpcAppSystemLockedException;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/dialogs/action.dart';
import 'package:qunleashed/components/navigation.dart';
import 'package:qunleashed/pages/apps/actions.dart';

import 'fake_app_client.dart';
import 'pump_fresh.dart';

/// The busy dialog `launchApp` shows, and its one button: open the remote
/// control, where whatever holds the Flipper can be closed.
void main() {
  setUp(() {
    registerRoute(
      AppRoute.remoteControl,
      (context, args) => const Text('remote control'),
    );
  });

  /// A Run button whose element is replaced each time [card] changes.
  ///
  /// Each test launches its own [target]: the launch guard holds it until the
  /// dialog closes, so a test that failed with the dialog up would otherwise
  /// fail the next one at its first tap instead of at its own check.
  Future<void> pumpCard(
    WidgetTester tester,
    ValueNotifier<int> card, {
    required String target,
  }) {
    return pumpFresh(
      tester,
      home: Scaffold(
        body: ValueListenableBuilder<int>(
          valueListenable: card,
          builder: (_, generation, _) => Builder(
            key: ValueKey(generation),
            builder: (context) => ElevatedButton(
              onPressed: () => launchApp(
                context,
                () async =>
                    throw rpcFailure(FlipperRpcAppSystemLockedException.new),
                target: target,
              ),
              child: const Text('run'),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> openBusyDialog(WidgetTester tester) async {
    await tester.tap(find.text('run'));
    await tester.pumpAndSettle();
    expect(find.text(kFlipperBusyMessage), findsOneWidget);
  }

  testWidgets('opens the remote control and closes itself', (tester) async {
    final card = ValueNotifier<int>(0);
    addTearDown(card.dispose);
    await pumpCard(tester, card, target: 'nfc');
    await openBusyDialog(tester);

    await tester.tap(find.text(kFlipperBusyAction));
    await tester.pumpAndSettle();

    expect(find.text('remote control'), findsOneWidget);
    expect(find.text(kFlipperBusyMessage, skipOffstage: false), findsNothing);
  });

  // What asked for the launch can be replaced while the dialog is up -
  // `launchApp`'s `onAction` says how. A navigator lookup from its context
  // then throws: a null check inside `Navigator.of` in the release reports,
  // the "deactivated widget's ancestor" assertion here in debug.
  // QUNLEASHED-2K.
  testWidgets('still opens it once the card that asked is gone', (
    tester,
  ) async {
    final card = ValueNotifier<int>(0);
    addTearDown(card.dispose);
    await pumpCard(tester, card, target: 'subghz');
    await openBusyDialog(tester);

    card.value++;
    await tester.pump();

    await tester.tap(find.text(kFlipperBusyAction));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('remote control'), findsOneWidget);
    expect(find.text(kFlipperBusyMessage, skipOffstage: false), findsNothing);
  });
}
