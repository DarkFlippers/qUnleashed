import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/app.dart';
import 'package:qunleashed/app/routes.dart';
import 'package:qunleashed/pages/apps/install_file/page.dart';
import 'package:qunleashed/pages/archive/incoming/page.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/incoming_file/service.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/location/position_feed.dart';
import 'package:qunleashed/services/permissions/center.dart';
import 'package:qunleashed/services/telemetry/settings.dart';
import 'package:re_editor/re_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'fap_fixture.dart';
import 'firmware_fixture.dart';
import 'incoming_fakes.dart';
import 'kept_lines.dart';
import 'pump_until.dart';
import 'view_size.dart';

/// A file from another app, from its arrival to the page it opens on, in the
/// whole app.
void main() {
  useTempArchiveRoot('incoming_open');

  late DeviceController device;
  late FakePhone phone;
  late io.Directory cache;

  setUpAll(registerAppRoutes);

  setUp(() {
    resetFirmwareState();
    recordKeptLines();
    phone = FakePhone();
    cache = io.Directory.systemTemp.createTempSync('qunleashed_incoming');
    // The firmware card's drop region starts the drag-and-drop plugin, which
    // first asks the engine for a handle - a call this file's real async
    // (`runUntil`, `runTurns`) lets fail, and the throw lands in whichever
    // test is running. Held unanswered here, as the page tests do.
    holdDragAndDropPlugin();
  });
  tearDown(() {
    if (cache.existsSync()) cache.deleteSync(recursive: true);
  });

  /// What `IncomingFileChannel.kt` leaves for a file it copied.
  Map<String, Object?> copied(String name, List<int> bytes) {
    final folder = cache.createTempSync();
    final copy = io.File('${folder.path}/content')..writeAsBytesSync(bytes);
    return {'name': name, 'path': copy.path};
  }

  Future<void> shows(WidgetTester tester, Finder what) async {
    await runUntil(
      tester,
      () => what.evaluate().isNotEmpty,
      reason: '${what.describeMatch(Plurality.one)} should come up',
      steps: 400,
      frame: const Duration(milliseconds: 20),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(what, findsOneWidget);
  }

  Future<void> start(WidgetTester tester) async {
    sizeView(tester, const Size(400, 900));
    final (controller, client) = mountedDevice();
    device = controller;
    await tester.pumpWidget(
      QUnleashedApp(
        client: client,
        diagnostics: DiagnosticsSettings(),
        permissions: PermissionCenter(),
        positions: PositionFeed(),
        device: device,
        incomingFiles: IncomingFiles(),
      ),
    );
    await runTurns(tester);
  }

  const sub = 'Filetype: Flipper SubGhz Key File\n';

  testWidgets('the one the app was started with opens in the editor', (
    tester,
  ) async {
    phone.waiting.add(copied('Gate.sub', sub.codeUnits));
    await start(tester);
    await shows(tester, find.byType(IncomingFilePage));
    await shows(tester, find.byType(CodeEditor));
    expect(find.text('Gate.sub'), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('one that arrives later opens too, over the first', (
    tester,
  ) async {
    await start(tester);
    expect(find.byType(IncomingFilePage), findsNothing);
    await phone.send(copied('One.sub', sub.codeUnits));
    await shows(tester, find.text('One.sub'));
    await phone.send(copied('Two.nfc', 'x'.codeUnits));
    await shows(tester, find.text('Two.nfc'));

    await tester.pageBack();
    await runTurns(tester);
    await shows(tester, find.text('One.sub'));
    await closeDevice(tester, device);
  });

  testWidgets('two at once both open', (tester) async {
    phone.waiting.addAll([
      copied('One.sub', sub.codeUnits),
      copied('Two.sub', sub.codeUnits),
    ]);
    await start(tester);
    final pages = find.byType(IncomingFilePage, skipOffstage: false);
    await runUntil(
      tester,
      () => pages.evaluate().length == 2,
      reason: 'both files should be open',
      steps: 400,
      frame: const Duration(milliseconds: 20),
    );
    await closeDevice(tester, device);
  });

  testWidgets('it waits until the window about reports is answered', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    phone.waiting.add(copied('Gate.sub', sub.codeUnits));
    await start(tester);
    final question = find.text(l10nGlobal.diagnosticsConsentTitle);
    expect(question, findsOneWidget);
    expect(find.byType(IncomingFilePage), findsNothing);
    expect(phone.waiting, hasLength(1));

    Navigator.of(tester.element(question)).pop();
    await shows(tester, find.byType(IncomingFilePage));
    await closeDevice(tester, device);
  });

  testWidgets('an app opens on the page that installs it', (tester) async {
    phone.waiting.add(copied('snake.fap', buildFap()));
    await start(tester);
    await shows(tester, find.byType(InstallFilePage));
    expect(find.byType(CodeEditor), findsNothing);
    expect(cache.listSync(), isEmpty, reason: 'the page has the bytes');
    await closeDevice(tester, device);
  });

  testWidgets('what is no Flipper file is named, and its copy deleted', (
    tester,
  ) async {
    phone.waiting.add(copied('Invoice.pdf', '%PDF'.codeUnits));
    await start(tester);
    await shows(tester, find.text(l10nGlobal.incomingUnsupportedTitle));
    expect(find.text('Invoice.pdf'), findsOneWidget);
    expect(find.textContaining('.sub, '), findsOneWidget);
    expect(cache.listSync(), isEmpty);
    await closeDevice(tester, device);
  });

  testWidgets('one that is too large, and one that could not be read', (
    tester,
  ) async {
    phone.waiting.add({
      'name': 'big.sub',
      'error': 'tooLarge',
      'maxBytes': 32 * 1024 * 1024,
    });
    await start(tester);
    await shows(tester, find.text(l10nGlobal.incomingTooLarge('32.0 MB')));
    await tester.tap(find.text(l10nGlobal.commonOk));
    await runTurns(tester);

    await phone.send({'error': 'unreadable', 'cause': 'SecurityException'});
    await shows(tester, find.text(l10nGlobal.incomingUnreadable));
    await closeDevice(tester, device);
  });

  testWidgets('a copy that is gone says so, and the log says why', (
    tester,
  ) async {
    phone.waiting.add({
      'name': 'My garage.sub',
      'path': '${cache.path}/gone/content',
    });
    await start(tester);
    await shows(tester, find.text(l10nGlobal.incomingUnreadable));
    expect(find.text('My garage.sub'), findsOneWidget);
    final said = keptLines.where((l) => l.contains('[IncomingFile]'));
    expect(said.single, contains('PathNotFoundException'));
    await closeDevice(tester, device);
  });
}
