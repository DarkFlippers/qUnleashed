// What a right-click in the file browser opens (#690).
//
// It used to be the sheet a phone gets, in the middle of the window and away
// from the row. It is a menu at the pointer now, built from the same list as
// the sheet - or, on a row that is part of a selection, from the list the app
// bar's actions show. Both halves go through the real page here, because which
// of the two lists a row gets is the page's decision.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/menu.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/archive/widgets/actions_sheet.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';

void main() {
  late DeviceController device;

  setUp(() => (device, _) = mountedDevice());

  Future<void> pumpBrowser(WidgetTester tester, {bool grid = false}) async {
    await tester.pumpWidget(
      wrapWithDevice(FileManagerPage(client: FolderAndFileFlipper()), device),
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
    // Both of the editor's buttons are on the screen: the row overflowed.
    expect(find.byIcon(Icons.check_rounded).hitTestable(), findsOneWidget);

    await closeDevice(tester, device);
  });

  // A tile has no editor, and Rename there renamed the file to its own name.
  testWidgets('a tile offers the same but for Rename', (tester) async {
    await pumpBrowser(tester, grid: true);
    await rightClick(tester, tester.getCenter(find.text('notes.txt')));

    expect(menu(tester), contains(l10nGlobal.fmDownload));
    expect(menu(tester), isNot(contains(l10nGlobal.fmRename)));
    expect(find.byType(ActionsGrid), findsNothing);

    await tester.tapAt(Offset.zero);
    await settle(tester);
    await closeDevice(tester, device);
  });

  for (final grid in [false, true]) {
    final where = grid ? 'tile' : 'row';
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
