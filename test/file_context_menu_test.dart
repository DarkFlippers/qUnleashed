// What a right-click in the file browser opens (#690).
//
// It used to be the sheet a phone gets, in the middle of the window and away
// from the row. It is a menu at the pointer now, built from the same list as
// the sheet - or, on a row that is part of a selection, from the list the app
// bar's actions show. Both halves go through the real page here, because which
// of the two lists a row gets is the page's decision.
import 'package:flipperlib/flipperlib.dart' show ListResponse, Main;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/menu.dart';
import 'package:qunleashed/pages/archive/browser/columns.dart';
import 'package:qunleashed/pages/archive/browser/controller.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/archive/browser/share_remote_file.dart';
import 'package:qunleashed/pages/archive/browser/widgets/file_row.dart';
import 'package:qunleashed/pages/archive/browser/widgets/file_table.dart';
import 'package:qunleashed/pages/archive/widgets/actions_sheet.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';
import 'kept_lines.dart';

/// Lists what [names] holds at the time, so a test can add to the folder.
class _ChangingFlipper extends FolderAndFileFlipper {
  final names = ['notes.txt'];

  @override
  List<Main> framesFor(Main request) => request.hasStorageListRequest()
      ? [
          Main(
            storageListResponse: ListResponse()
              ..file.addAll([dir('badusb'), for (final n in names) tag(n)]),
          ),
        ]
      : const [];
}

void main() {
  late DeviceController device;
  late _ChangingFlipper flipper;

  setUp(() {
    (device, _) = mountedDevice();
    flipper = _ChangingFlipper();
  });

  Future<void> pumpBrowser(WidgetTester tester, {bool grid = false}) async {
    await tester.pumpWidget(
      wrapWithDevice(FileManagerPage(client: flipper), device),
    );
    await settle(tester);
    if (grid) {
      await tester.tap(find.byIcon(Icons.grid_view_rounded));
      await settle(tester);
    }
    expect(find.text('notes.txt'), findsOneWidget);
    expect(find.text('badusb'), findsOneWidget);
  }

  Future<void> rightClick(WidgetTester tester, Offset at) async {
    await tester.tapAt(at, buttons: kSecondaryMouseButton);
    await settle(tester);
  }

  List<String> menu(WidgetTester tester) => [
    for (final line in tester.widgetList<MenuLine>(find.byType(MenuLine)))
      line.label,
  ];

  testWidgets('a row opens a menu at the pointer, with what its sheet offers', (
    tester,
  ) async {
    await pumpBrowser(tester);
    final row = tester.getCenter(find.text('notes.txt'));
    await rightClick(tester, row);

    final offered = menu(tester);
    expect(offered, contains(l10nGlobal.fmRename));
    expect(offered.last, l10nGlobal.commonDelete);
    expect(
      tester.widget<MenuLine>(find.byType(MenuLine).last).destructive,
      isTrue,
    );
    expect(find.byType(ActionsGrid), findsNothing);
    final opened = tester.getTopLeft(find.byType(MenuLine).first);
    expect((opened - row).distance, lessThan(40));

    await tester.tapAt(Offset.zero);
    await settle(tester);
    expect(find.byType(MenuLine), findsNothing, reason: 'premise: it is shut');
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await settle(tester);
    expect([
      for (final action
          in tester.widget<ActionsGrid>(find.byType(ActionsGrid)).actions)
        action.label,
    ], offered);

    await tester.tapAt(Offset.zero);
    await settle(tester);
    await closeDevice(tester, device);
  });

  testWidgets('and what is picked in it happens', (tester) async {
    await pumpBrowser(tester);
    await rightClick(tester, tester.getCenter(find.text('notes.txt')));

    await tester.tap(find.text(l10nGlobal.fmRename));
    await settle(tester);

    expect(find.byType(MenuLine), findsNothing);
    expect(find.widgetWithText(TextField, 'notes.txt'), findsOneWidget);
    // The check is last in the row: with the name at full width it was past
    // the right edge, and the row overflowed.
    expect(find.byIcon(Icons.check_rounded).hitTestable(), findsOneWidget);

    await closeDevice(tester, device);
  });

  // A tile has no editor, and Rename there renamed the file to its own name.
  testWidgets('a tile offers the same but for Rename', (tester) async {
    await pumpBrowser(tester, grid: true);
    final tile = tester.getCenter(find.text('notes.txt'));
    await rightClick(tester, tile);

    expect(menu(tester), [
      l10nGlobal.fmCopy,
      l10nGlobal.fmMove,
      l10nGlobal.fmDownload,
      l10nGlobal.fileEmulate,
      l10nGlobal.fileEdit,
      isShareSupported ? l10nGlobal.shareShare : l10nGlobal.fileClipboard,
      l10nGlobal.commonDelete,
    ]);
    expect(find.byType(ActionsGrid), findsNothing);
    final opened = tester.getTopLeft(find.byType(MenuLine).first);
    expect((opened - tile).distance, lessThan(40));

    await tester.tapAt(Offset.zero);
    await settle(tester);
    await closeDevice(tester, device);
  });

  // A file that lands in the folder while the menu is open moves every row
  // after it, and a moved row is a new one: the menu's own is gone.
  group('a row that moved while its menu was open', () {
    Future<void> openThenMove(WidgetTester tester) async {
      await pumpBrowser(tester);
      await rightClick(tester, tester.getCenter(find.text('notes.txt')));
      final row = tester.element(find.byType(FileTableRow).last);
      flipper.names.insert(0, 'landed.txt');
      await tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await settle(tester);
      expect(find.text('landed.txt'), findsOneWidget);
      expect(row.mounted, isFalse, reason: 'premise: it was built anew');
    }

    testWidgets('still does what was picked, to its file', (tester) async {
      await openThenMove(tester);
      await tester.tap(find.text(l10nGlobal.commonDelete));
      await settle(tester);

      expect(find.text(l10nGlobal.fmDeleteOne('notes.txt')), findsOneWidget);

      await tester.tapAt(Offset.zero);
      await settle(tester);
      await closeDevice(tester, device);
    });

    testWidgets('and does not open an editor it no longer has', (tester) async {
      recordKeptLines();
      await openThenMove(tester);
      await tester.tap(find.text(l10nGlobal.fmRename));
      await settle(tester);

      expect(find.widgetWithText(TextField, 'notes.txt'), findsNothing);
      expect(keptAbout('open the row menu'), isEmpty, reason: 'it did throw');

      await closeDevice(tester, device);
    });
  });

  group('a file still being uploaded opens nothing', () {
    final entry = RemoteEntry(
      name: 'half.sub',
      size: 10,
      isDir: false,
      pending: true,
    );
    final actions = FileEntryActions(onDelete: () {});
    for (final (where, child) in [
      (
        'row',
        FileTableRow(
          entry: entry,
          cols: const [(col: FileCol('Name', 0), width: 400)],
          actions: actions,
          onTap: () {},
        ),
      ),
      (
        'tile',
        SizedBox(
          width: 120,
          height: 140,
          child: FileGridTile(entry: entry, actions: actions, onTap: () {}),
        ),
      ),
    ]) {
      testWidgets('as a $where', (tester) async {
        await tester.pumpWidget(wrapWithDevice(Scaffold(body: child), device));
        await settle(tester);
        await rightClick(tester, tester.getCenter(find.text('half.sub')));

        expect(find.byType(MenuLine), findsNothing);

        await closeDevice(tester, device);
      });
    }
  });

  for (final grid in [false, true]) {
    final where = grid ? 'tile' : 'row';
    testWidgets('one selected $where can${grid ? 'not' : ''} be renamed', (
      tester,
    ) async {
      await pumpBrowser(tester, grid: grid);
      await tester.longPress(find.text('badusb'));
      await settle(tester);

      await rightClick(tester, tester.getCenter(find.text('badusb')));

      expect(menu(tester).contains(l10nGlobal.fmRename), !grid);
      expect(menu(tester), contains(l10nGlobal.fmDownload));

      await tester.tapAt(Offset.zero);
      await settle(tester);
      await closeDevice(tester, device);
    });

    testWidgets('a selected $where opens it on the whole selection', (
      tester,
    ) async {
      await pumpBrowser(tester, grid: grid);
      await tester.longPress(find.text('badusb'));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.select_all_rounded));
      await settle(tester);

      await rightClick(tester, tester.getCenter(find.text('notes.txt')));
      expect(menu(tester), [
        l10nGlobal.fmDownload,
        l10nGlobal.fmCopy,
        l10nGlobal.fmMove,
        l10nGlobal.commonDelete,
      ]);
      await tester.tap(find.text(l10nGlobal.commonDelete));
      await settle(tester);

      expect(find.text(l10nGlobal.fmDeleteMany(2)), findsOneWidget);

      await tester.tapAt(Offset.zero);
      await settle(tester);
      await closeDevice(tester, device);
    });

    testWidgets('and a $where outside the selection opens it on itself', (
      tester,
    ) async {
      await pumpBrowser(tester, grid: grid);
      await tester.longPress(find.text('badusb'));
      await settle(tester);

      await rightClick(tester, tester.getCenter(find.text('notes.txt')));
      await tester.tap(find.text(l10nGlobal.commonDelete));
      await settle(tester);

      expect(find.text(l10nGlobal.fmDeleteOne('notes.txt')), findsOneWidget);

      await tester.tapAt(Offset.zero);
      await settle(tester);
      await closeDevice(tester, device);
    });
  }
}
