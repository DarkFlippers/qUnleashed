// Back on Files, and back with Files out of sight.
//
// Files refuses back while it has a step of its own to take - a selection to
// clear, a search to close, a folder to go up - and lets it through once it has
// none. It used to refuse every pop, and pop its route itself at the root of
// storage: in the shell that route is the app's only one, so back there took
// the whole app off the screen. And once visited it stays mounted in the
// shell's stack, where it went on refusing back from behind every other page,
// stepping up a folder nobody could see.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide File;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/app.dart';
import 'package:qunleashed/app/nav_bar.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/permissions/center.dart';
import 'package:qunleashed/services/telemetry/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';
import 'view_size.dart';

void main() {
  setUp(() {
    resetFirmwareState();
    // ADR 0013 §1's notice would be up over the shell, and back would close it.
    SharedPreferences.setMockInitialValues(const {
      'diagnostics.notice_shown': true,
    });
  });

  /// What the app tells the system about back: [pops] each time it hands a
  /// back to the system - on Android, leaving for the home screen - and [told]
  /// each time it says whether back is its own, which Android 16 reads before
  /// it asks the app at all.
  ({List<String> pops, List<bool> told}) platform(WidgetTester tester) {
    final pops = <String>[];
    final told = <bool>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') pops.add(call.method);
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
        told.add(call.arguments as bool);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    return (pops: pops, told: told);
  }

  List<String> systemPops(WidgetTester tester) => platform(tester).pops;

  /// The breadcrumb Files draws for /ext, shown or not: there while Files is
  /// in /ext, gone at the root of storage.
  final inExt = find.descendant(
    of: find.byType(FileManagerPage, skipOffstage: false),
    matching: find.text('ext', skipOffstage: false),
    skipOffstage: false,
  );

  NavigatorState navigator(WidgetTester tester) =>
      tester.state<NavigatorState>(find.byType(Navigator));

  /// Files pushed over another page, opened on /ext.
  Future<DeviceController> pushFiles(WidgetTester tester) async {
    final (device, _) = mountedDevice();
    await tester.pumpWidget(wrapWithDevice(const SizedBox.expand(), device));
    unawaited(
      navigator(tester).push(
        MaterialPageRoute<void>(
          builder: (_) => FileManagerPage(client: ListingFlipper()),
        ),
      ),
    );
    await settle(tester);
    return device;
  }

  /// Files as the first page, as in the shell, at the root of storage.
  Future<DeviceController> pumpFilesAtRoot(WidgetTester tester) async {
    final (device, _) = mountedDevice();
    await tester.pumpWidget(
      wrapWithDevice(
        FileManagerPage(client: _FolderFlipper(), initialPath: '/'),
        device,
      ),
    );
    await settle(tester);
    return device;
  }

  /// The whole app on a wide window, where the side bar reaches Files.
  Future<DeviceController> pumpShell(WidgetTester tester) async {
    sizeView(tester, const Size(1200, 800));
    final (device, client) = mountedDevice();
    await tester.pumpWidget(
      QUnleashedApp(
        client: client,
        diagnostics: DiagnosticsSettings(),
        permissions: PermissionCenter(),
        device: device,
      ),
    );
    await tester.pumpAndSettle();
    return device;
  }

  Future<void> goTo(WidgetTester tester, String destination) async {
    await tester.tap(
      find.descendant(
        of: find.byType(FlipperRailButton),
        matching: find.text(destination),
      ),
    );
    await settle(tester);
  }

  testWidgets('back on another page leaves Files in its folder, and goes to '
      'the system', (tester) async {
    final pops = systemPops(tester);
    final device = await pumpShell(tester);

    await goTo(tester, l10nGlobal.fmFiles);
    expect(inExt, findsOneWidget, reason: 'Files opens on /ext');

    await goTo(tester, l10nGlobal.navDevice);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      pops,
      hasLength(1),
      reason: 'Files kept back from behind the device page',
    );

    await goTo(tester, l10nGlobal.fmFiles);
    expect(
      inExt,
      findsOneWidget,
      reason: 'Files was walked up a folder out of sight',
    );

    await closeDevice(tester, device);
  });

  testWidgets('back on Files walks it up to the root of storage, and there '
      'goes to the system with the app still on screen', (tester) async {
    final pops = systemPops(tester);
    final device = await pumpShell(tester);
    await goTo(tester, l10nGlobal.fmFiles);

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(pops, isEmpty, reason: 'back is the step up from /ext');
    expect(inExt, findsNothing, reason: 'back is the step up from /ext');

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      find.byType(FileManagerPage),
      findsOneWidget,
      reason: "back popped the shell's route, the only one there is",
    );
    expect(pops, hasLength(1));

    await closeDevice(tester, device);
  });

  testWidgets("and Android is told back is the app's only while Files is "
      'shown with a step to take', (tester) async {
    // `handlePopRoute` above starts after the system has chosen to ask the
    // app. On Android 16 that choice is made from what the app last told it,
    // so a page refusing from behind the others kept the app saying back was
    // its own.
    final told = platform(tester).told;
    // The app tells the system nothing until it has a lifecycle state, which
    // a test does not get by itself.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final device = await pumpShell(tester);

    await goTo(tester, l10nGlobal.fmFiles);
    expect(told.last, isTrue, reason: '/ext has a folder above it');

    await goTo(tester, l10nGlobal.navDevice);
    expect(
      told.last,
      isFalse,
      reason: 'Files kept back from behind the device page',
    );

    await goTo(tester, l10nGlobal.fmFiles);
    expect(told.last, isTrue);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      told.last,
      isFalse,
      reason: 'Files kept back at the root of storage',
    );

    await closeDevice(tester, device);
  });

  testWidgets('pushed over another page, Files is walked up and then closed '
      'by back, without the system asked', (tester) async {
    final pops = systemPops(tester);
    final device = await pushFiles(tester);

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(inExt, findsNothing, reason: 'back is the step up from /ext');
    expect(navigator(tester).canPop(), isTrue, reason: 'back closed Files');

    await tester.binding.handlePopRoute();
    await settle(tester);
    // The route, not the page: the page is on screen until the route's exit
    // has run, and how long that takes is not what this is about.
    expect(
      navigator(tester).canPop(),
      isFalse,
      reason: 'Files is still pushed',
    );
    expect(pops, isEmpty);

    await closeDevice(tester, device);
  });

  // At the root of storage there is no folder to go up, so the selection and
  // the search are the only steps that keep back on Files.
  testWidgets('at the root of storage, back clears a selection before it '
      'goes to the system', (tester) async {
    final pops = systemPops(tester);
    final device = await pumpFilesAtRoot(tester);
    await tester.longPress(find.text('badusb'));
    await settle(tester);
    final selected = find.text(l10nGlobal.selectedCount(1));
    expect(selected, findsOneWidget, reason: 'the long press selected nothing');

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(selected, findsNothing);
    expect(pops, isEmpty, reason: 'back left with the selection up');

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(pops, hasLength(1));

    await closeDevice(tester, device);
  });

  testWidgets('and a search before it goes to the system', (tester) async {
    final pops = systemPops(tester);
    final device = await pumpFilesAtRoot(tester);
    final search = find.byType(TextField);
    await tester.enterText(search, 'app');
    await settle(tester);

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      tester.widget<TextField>(search).controller!.text,
      isEmpty,
      reason: 'back left the search up',
    );
    expect(pops, isEmpty, reason: 'back left with the search up');

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(pops, hasLength(1));

    await closeDevice(tester, device);
  });
}

/// A Flipper whose every folder holds a folder, `badusb` - a row a long press
/// selects, where a file's row is a drag source - and a file, the listing
/// `file_manager_select_all_test.dart` lays out cleanly in the test font.
class _FolderFlipper with FlipperRpcFake, ArchiveRpcFake {
  @override
  List<Main> framesFor(Main request) => request.hasStorageListRequest()
      ? [
          Main(
            storageListResponse: ListResponse()
              ..file.addAll([dir('badusb'), tag('notes.txt')]),
          ),
        ]
      : const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
