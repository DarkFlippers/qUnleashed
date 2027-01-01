import 'dart:async';

import 'package:flipperlib/flipperlib.dart'
    show FlipperRpcAppSystemLockedException;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/dialogs/action.dart';
import 'package:qunleashed/components/navigation.dart';
import 'package:qunleashed/pages/apps/actions.dart';
import 'package:qunleashed/pages/apps/manager/widgets/app_action.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'fake_app_client.dart';
import 'open_above.dart';
import 'pump_fresh.dart';

/// What `launchApp` answers - the remote control, the busy dialog or why the
/// app did not start - when what was tapped, or the page it was on, goes while
/// the Flipper answers, and what the busy dialog's button does.
///
/// Each test launches its own target: the launch guard holds one until its
/// answer is done, the busy dialog closed included, so a test that ends with
/// the dialog up - two do, and any that fails there - would otherwise fail the
/// next one at its first tap instead of at its own check.
void main() {
  setUp(() {
    registerRoute(
      AppRoute.remoteControl,
      (context, args) => const Text('remote control'),
    );
  });

  // Offstage included: what an opaque route covers is offstage, so a plain
  // `find.text` would miss a busy dialog left open under the remote control.
  // Any failure toast, not only the one these tests cause: a throw after the
  // wait lands in the same `catch` and says the app did not start.
  final remoteControl = find.text('remote control', skipOffstage: false);
  final busyDialog = find.text(kFlipperBusyMessage, skipOffstage: false);
  final failure = find.textContaining('no answer', skipOffstage: false);
  final anyFailure = find.textContaining(
    l10n.appOpenFailed(''),
    skipOffstage: false,
  );

  Object busyError() => rpcFailure(FlipperRpcAppSystemLockedException.new);
  Never busy() => throw busyError();

  Widget openButton(String target, Future<void> Function() start) => Builder(
    builder: (context) => ElevatedButton(
      onPressed: () => launchApp(context, start, target: target),
      child: const Text('open'),
    ),
  );

  /// An Open button whose element is replaced each time the card it answers
  /// changes, as a reconnect reloading the catalog or the screen turning does
  /// to a card.
  Future<ValueNotifier<int>> pumpCard(
    WidgetTester tester, {
    required String target,
    required Future<void> Function() start,
  }) async {
    final card = ValueNotifier<int>(0);
    addTearDown(card.dispose);
    await pumpFresh(
      tester,
      home: Scaffold(
        body: ValueListenableBuilder<int>(
          valueListenable: card,
          builder: (_, generation, _) => KeyedSubtree(
            key: ValueKey(generation),
            child: openButton(target, start),
          ),
        ),
      ),
    );
    return card;
  }

  Future<void> openBusyDialog(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(busyDialog, findsOneWidget);
  }

  group('once the card that was tapped is replaced while the Flipper '
      'answers', () {
    // Replaced, not closed: its page is still open, so the answer is still
    // wanted. It used to be dropped on `context.mounted`. #866.
    Future<Completer<void>> runAndReplace(
      WidgetTester tester, {
      required String target,
    }) async {
      final answer = Completer<void>();
      final card = await pumpCard(
        tester,
        target: target,
        start: () => answer.future,
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      card.value++;
      await tester.pump();
      return answer;
    }

    testWidgets('opens the remote control', (tester) async {
      final answer = await runAndReplace(tester, target: 'nfc');

      answer.complete();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(remoteControl, findsOneWidget);
      expect(anyFailure, findsNothing);
    });

    testWidgets('shows the busy dialog', (tester) async {
      final answer = await runAndReplace(tester, target: 'subghz');

      answer.completeError(busyError());
      await tester.pumpAndSettle();

      expect(busyDialog, findsOneWidget);
    });

    testWidgets('says why the app did not start', (tester) async {
      final answer = await runAndReplace(tester, target: 'infrared');

      answer.completeError(StateError('no answer'));
      await tester.pumpAndSettle();

      expect(failure, findsOneWidget);
      expect(anyFailure, findsOneWidget);
    });
  });

  group('once the page that asked is closed while the Flipper answers', () {
    // Closing the page is going somewhere else: an app that started then gets
    // no remote control pushed over wherever that is, but a busy Flipper or a
    // failure is still said, being the only word that the app did not start.
    Future<Completer<void>> runAndClose(
      WidgetTester tester, {
      required String target,
    }) async {
      final answer = Completer<void>();
      await pumpFresh(tester, home: const Text('home'));
      await openAbove(
        tester,
        Scaffold(body: openButton(target, () => answer.future)),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await closeTop(tester);
      return answer;
    }

    testWidgets('opens no remote control', (tester) async {
      final answer = await runAndClose(tester, target: 'gpio');

      answer.complete();
      await tester.pumpAndSettle();

      expect(find.text('home'), findsOneWidget);
      expect(remoteControl, findsNothing);
      expect(anyFailure, findsNothing);
    });

    testWidgets('still shows the busy dialog', (tester) async {
      final answer = await runAndClose(tester, target: 'ibutton');

      answer.completeError(busyError());
      await tester.pumpAndSettle();

      expect(busyDialog, findsOneWidget);
    });

    testWidgets('still says why the app did not start', (tester) async {
      final answer = await runAndClose(tester, target: 'u2f');

      answer.completeError(StateError('no answer'));
      await tester.pumpAndSettle();

      expect(failure, findsOneWidget);
      expect(anyFailure, findsOneWidget);
    });
  });

  // The app manager and its installer launch from their app's action sheet,
  // which closes itself before the launch starts. The page that asked is then
  // the one under the sheet; started the other way round, it would be the
  // sheet, closed by the time the Flipper answers, and the remote control
  // would never open.
  testWidgets("opens the remote control from an app's action sheet", (
    tester,
  ) async {
    final answer = Completer<void>();
    await pumpFresh(
      tester,
      home: Scaffold(
        body: Builder(
          builder: (page) => ElevatedButton(
            onPressed: () => AppActionSheet.show(
              page,
              icon: const SizedBox(),
              title: 'Weather',
              subtitle: '',
              details: const SizedBox(),
              actions: (_) => [
                AppActionEntry(
                  label: 'open',
                  icon: Icons.play_arrow_rounded,
                  color: Colors.green,
                  onTap: () =>
                      launchApp(page, () => answer.future, target: 'weather'),
                ),
              ],
            ),
            child: const Text('actions'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    answer.complete();
    await tester.pumpAndSettle();

    expect(remoteControl, findsOneWidget);
  });

  group("the busy dialog's Remote control button", () {
    testWidgets('opens the remote control and closes the dialog', (
      tester,
    ) async {
      await pumpCard(tester, target: 'snake', start: busy);
      await openBusyDialog(tester);

      await tester.tap(find.text(kFlipperBusyAction));
      await tester.pumpAndSettle();

      expect(remoteControl, findsOneWidget);
      expect(busyDialog, findsNothing);
    });

    // What asked for the launch can be replaced while the dialog is up -
    // `launchApp` says how. A navigator lookup from its context then throws: a
    // null check inside `Navigator.of` in the release reports, the
    // "deactivated widget's ancestor" assertion here in debug. QUNLEASHED-2K.
    testWidgets('still opens it once the card that asked is gone', (
      tester,
    ) async {
      final card = await pumpCard(tester, target: 'tetris', start: busy);
      await openBusyDialog(tester);

      card.value++;
      await tester.pump();

      await tester.tap(find.text(kFlipperBusyAction));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(remoteControl, findsOneWidget);
      expect(busyDialog, findsNothing);
    });
  });

  // The launch guard holds the app until the busy dialog has closed. Held past
  // that, Open would be inert for this app until the app is restarted, logging
  // only that a launch was "already in flight". #868.
  testWidgets('lets Open start the app again once the busy dialog closes', (
    tester,
  ) async {
    var starts = 0;
    await pumpCard(
      tester,
      target: 'arkanoid',
      start: () async {
        starts++;
        busy();
      },
    );
    await openBusyDialog(tester);

    // The barrier, which closes the dialog without opening anything over Open.
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(busyDialog, findsNothing);

    await openBusyDialog(tester);
    expect(starts, 2);
  });

  // The same, after a failure toast: where appStart's fifteen seconds running
  // out lands.
  testWidgets('lets Open start the app again once it failed', (tester) async {
    var starts = 0;
    await pumpCard(
      tester,
      target: 'clock',
      start: () async {
        starts++;
        throw StateError('no answer');
      },
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(failure, findsOneWidget);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(starts, 2);
  });
}
