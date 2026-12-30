import 'package:flipperlib/flipperlib.dart'
    show FlipperRpcAppSystemLockedException;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/dialogs/action.dart';
import 'package:qunleashed/components/navigation.dart';
import 'package:qunleashed/pages/apps/actions.dart';
import 'package:qunleashed/theme/theme.dart';

import 'fake_app_client.dart';

/// The busy dialog `launchApp` shows, and its one button: open the remote
/// control, where whatever holds the Flipper can be closed.
void main() {
  setUp(() {
    registerRoute(
      AppRoute.remoteControl,
      (context, args) => const Text('remote control'),
    );
  });

  /// A Run button whose element is replaced each time [card] changes, the way
  /// a list's cards are when the list under the dialog rebuilds.
  Future<void> pumpCard(WidgetTester tester, ValueNotifier<int> card) {
    return tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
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
                  target: 'nfc',
                ),
                child: const Text('run'),
              ),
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
    await pumpCard(tester, card);
    await openBusyDialog(tester);

    await tester.tap(find.text(kFlipperBusyAction));
    await tester.pumpAndSettle();

    expect(find.text('remote control'), findsOneWidget);
    expect(find.text(kFlipperBusyMessage, skipOffstage: false), findsNothing);
  });

  // The card that asked for the launch can be rebuilt away while the dialog is
  // up: a reconnect refreshes the list under it. Its context then answers no
  // navigator, and the push threw a null check from `Navigator.of` - in the
  // reports, after a run of Bluetooth reconnects. QUNLEASHED-2K.
  testWidgets('still opens it once the card that asked is gone', (
    tester,
  ) async {
    final card = ValueNotifier<int>(0);
    addTearDown(card.dispose);
    await pumpCard(tester, card);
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
