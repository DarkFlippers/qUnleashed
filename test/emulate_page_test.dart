import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/archive/category.dart';
import 'package:qunleashed/components/archive/models/key.dart';
import 'package:qunleashed/components/navigation.dart';
import 'package:qunleashed/pages/archive/emulate/page.dart';
import 'package:qunleashed/theme/theme.dart';

import 'fake_app_client.dart';

/// A Flipper that answers a start or a stop only when a test lets it.
class _SlowFlipper extends FakeAppClient {
  Completer<void>? startGate;
  Completer<void>? exitGate;

  @override
  Future<List<Main>> callRpcFrames(
    Main request, {
    Duration timeout = const Duration(seconds: 8),
    FlipperRequestPriority priority = FlipperRequestPriority.unattended,
    void Function(Main frame)? onFrame,
    void Function()? onSent,
    bool retainFrames = true,
    bool interleavable = false,
    bool pipelined = true,
  }) async {
    if (request.hasAppStartRequest()) await startGate?.future;
    if (request.hasAppExitRequest()) await exitGate?.future;
    return super.callRpcFrames(
      request,
      timeout: timeout,
      priority: priority,
      onFrame: onFrame,
    );
  }

  @override
  String? getName() => null;

  @override
  FlipperDevice? get connectedDevice => null;

  @override
  Stream<Map<String, String>> get deviceInfoUpdates => const Stream.empty();
}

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
  late _SlowFlipper flipper;

  setUp(() {
    flipper = _SlowFlipper();
    addTearDown(flipper.close);
    registerRoute(
      AppRoute.remoteControl,
      (_, _) => const Scaffold(body: Text('remote control')),
    );
  });

  NavigatorState navigator(WidgetTester tester) =>
      tester.state<NavigatorState>(find.byType(Navigator));

  Future<void> open(WidgetTester tester, Widget page) async {
    unawaited(
      navigator(tester).push(MaterialPageRoute<void>(builder: (_) => page)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> emulate(WidgetTester tester, ArchiveKey key) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: const Scaffold(body: Text('archive')),
      ),
    );
    await open(tester, EmulatePage(flipperKey: key, client: flipper));
  }

  /// Opens a file the way one from another app is opened: over whatever is on
  /// screen. Something is typed in it.
  Future<void> openFileAbove(WidgetTester tester) async {
    await open(tester, const Scaffold(body: TextField()));
    await tester.enterText(find.byType(TextField), 'typed');
  }

  Future<void> closeTop(WidgetTester tester) async {
    navigator(tester).pop();
    await tester.pumpAndSettle();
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

        await closeTop(tester);
        expect(find.text('remote control'), findsOneWidget);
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
