import 'dart:async';

import 'package:flipperlib/flipperlib.dart'
    show FlipperRpcAppSystemLockedException;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/models/key.dart';
import 'package:qunleashed/components/navigation.dart';
import 'package:qunleashed/pages/archive/emulate/page.dart';
import 'package:qunleashed/pages/tools/remote/desktop/input/keyboard_listener.dart';
import 'package:qunleashed/pages/tools/remote/desktop/models/models.dart';

import 'fake_app_client.dart';
import 'open_above.dart';
import 'pump_fresh.dart';

/// A script, which opens in an app of the Flipper's own.
ArchiveKey _script() => ArchiveKey(
  name: 'demo',
  category: ArchiveCategory.badusb,
  state: ArchiveKeyState.synced,
  extension: 'txt',
  remotePath: '/ext/badusb/demo.txt',
);

/// A tag, which is emulated from the page.
ArchiveKey _tag() => ArchiveKey(
  name: 'door',
  category: ArchiveCategory.nfc,
  state: ArchiveKeyState.synced,
  extension: 'nfc',
  remotePath: '/ext/nfc/door.nfc',
);

void main() {
  late FakeAppClient flipper;

  /// What the keyboard pressed on remote control.
  final pressed = <RemoteButton>[];

  setUp(() {
    flipper = FakeAppClient();
    pressed.clear();
    addTearDown(flipper.close);
    registerRoute(
      AppRoute.remoteControl,
      (_, _) => Scaffold(
        body: RemoteKeyboardListener(
          onHoldBegin: pressed.add,
          onHoldEnd: (_) {},
          child: const Text('remote control'),
        ),
      ),
    );
  });

  Future<void> emulate(WidgetTester tester, ArchiveKey key) async {
    await pumpFresh(tester, home: const Scaffold(body: Text('archive')));
    await openAbove(tester, EmulatePage(flipperKey: key, client: flipper));
  }

  group('opening an app on the Flipper', () {
    /// Up to where the Flipper is about to answer.
    Future<void> start(WidgetTester tester) {
      flipper.startGate = Completer();
      return emulate(tester, _script());
    }

    testWidgets('ends on remote control, in place of the page', (tester) async {
      await start(tester);
      flipper.startGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('remote control'), findsOneWidget);

      await closeTop(tester);
      expect(find.text('archive'), findsOneWidget);
    });

    for (final busy in [false, true]) {
      testWidgets('puts remote control under a file opened meanwhile'
          '${busy ? ', also when the Flipper is busy' : ''}', (tester) async {
        if (busy) {
          flipper.startThrows = rpcFailure(
            FlipperRpcAppSystemLockedException.new,
          );
        }
        await start(tester);
        await openFileAbove(tester);

        flipper.startGate!.complete();
        await tester.pumpAndSettle();
        expect(find.text('typed'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(pressed, isEmpty, reason: 'the file is being typed in');
        expect(tester.testTextInput.hasAnyClients, isTrue);

        await closeTop(tester);
        expect(find.text('remote control'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(pressed, [RemoteButton.ok]);
        await closeTop(tester);
        expect(find.text('archive'), findsOneWidget);
      });
    }

    testWidgets('opens nothing once Back was pressed, also while the page '
        'still slides out', (tester) async {
      await start(tester);
      navigator(tester).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(EmulatePage), findsOneWidget);

      flipper.startGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('archive'), findsOneWidget);
    });
  });

  group('Stop', () {
    Future<void> stop(WidgetTester tester) async {
      await emulate(tester, _tag());
      await tester.pumpAndSettle();
      flipper.exitGate = Completer();
      await tester.tap(find.byIcon(Icons.stop));
      await tester.pump();
    }

    testWidgets('closes the page once the Flipper has answered', (
      tester,
    ) async {
      await stop(tester);
      expect(find.byType(EmulatePage), findsOneWidget);

      flipper.exitGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('archive'), findsOneWidget);
    });

    testWidgets('leaves a file alone that was opened meanwhile, and closes the '
        'page under it', (tester) async {
      await stop(tester);
      await openFileAbove(tester);

      flipper.exitGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('typed'), findsOneWidget);

      await closeTop(tester);
      expect(find.text('archive'), findsOneWidget);
    });
  });
}
