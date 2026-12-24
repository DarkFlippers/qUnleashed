// What a right-click in the file browser opens (#690): a menu at the pointer,
// built from the same list as the sheet - or, on an entry that is part of a
// selection, from the list the app bar's actions show. Which of the two an
// entry gets is the page's decision, so those cases go through the real page.
import 'package:flipperlib/flipperlib.dart' show Main;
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

/// Lists what [names] holds at the time, so a test can add to the folder.
class _ChangingFlipper extends FolderAndFileFlipper {
  final names = ['notes.txt'];

  @override
  List<Main> framesFor(Main request) => request.hasStorageListRequest()
      ? [
          listingOf({
            '/ext': [dir('badusb'), for (final n in names) tag(n)],
            '/ext/badusb': [tag('notes.txt')],
          }, request.storageListRequest.path),
        ]
      : super.framesFor(request);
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

  Future<void> rightClickAt(WidgetTester tester, Offset at) async {
    await tester.tapAt(at, buttons: kSecondaryMouseButton);
    await settle(tester);
  }

  /// Right-clicks the entry called [name], and answers where.
  Future<Offset> rightClick(WidgetTester tester, String name) async {
    final at = tester.getCenter(find.text(name));
    await rightClickAt(tester, at);
    return at;
  }

  Future<void> refresh(WidgetTester tester) async {
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await settle(tester);
  }

  Future<void> selectAll(WidgetTester tester) async {
    await tester.longPress(find.text('badusb'));
    await settle(tester);
    await tester.tap(find.byIcon(Icons.select_all_rounded));
    await settle(tester);
  }

  List<String> menu(WidgetTester tester) => [
    for (final line in tester.widgetList<MenuLine>(find.byType(MenuLine)))
      line.label,
  ];

  List<String> sheet(WidgetTester tester) => [
    for (final action
        in tester.widget<ActionsGrid>(find.byType(ActionsGrid)).actions)
      action.label,
  ];

  /// A row's rename field, and not the page's own search field.
  final editor = find.descendant(
    of: find.byType(FileTableRow),
    matching: find.byType(TextField),
  );

  Future<void> shutMenu(WidgetTester tester) async {
    await tester.tapAt(Offset.zero);
    await settle(tester);
    expect(find.byType(MenuLine), findsNothing, reason: 'premise: it is shut');
  }

  testWidgets('a row opens a menu at the pointer, with what its sheet offers', (
    tester,
  ) async {
    await pumpBrowser(tester);
    final row = await rightClick(tester, 'notes.txt');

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

    await shutMenu(tester);
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await settle(tester);
    expect(sheet(tester), offered);
    // Its Rename opens the editor too, rather than renaming the file to the
    // name it has.
    await tester.tap(find.text(l10nGlobal.fmRename));
    await settle(tester);
    expect(find.widgetWithText(TextField, 'notes.txt'), findsOneWidget);

    await closeDevice(tester, device);
  });

  testWidgets('Copy copies and Move moves', (tester) async {
    await pumpBrowser(tester);
    for (final (action, banner) in [
      (l10nGlobal.fmCopy, l10nGlobal.fmCopying),
      (l10nGlobal.fmMove, l10nGlobal.fmMoving),
    ]) {
      await rightClick(tester, 'notes.txt');
      await tester.tap(find.text(action));
      await settle(tester);
      expect(find.textContaining('$banner notes.txt'), findsOneWidget);
    }

    await closeDevice(tester, device);
  });

  testWidgets('and what is picked in it happens', (tester) async {
    await pumpBrowser(tester);
    await rightClick(tester, 'notes.txt');

    await tester.tap(find.text(l10nGlobal.fmRename));
    await settle(tester);

    expect(find.byType(MenuLine), findsNothing);
    expect(find.widgetWithText(TextField, 'notes.txt'), findsOneWidget);
    // The check is last in the row: with the name at full width it was past
    // the right edge, and the row overflowed.
    expect(find.byIcon(Icons.check_rounded).hitTestable(), findsOneWidget);

    // Not another menu over the editor: Rename in it would discard the name
    // typed so far.
    final row = find.byType(FileTableRow).last;
    await rightClickAt(tester, tester.getBottomLeft(row) + const Offset(4, -4));
    expect(find.byType(MenuLine), findsNothing);

    await closeDevice(tester, device);
  });

  // Share sends one file, and there is nothing in a folder to edit.
  testWidgets('a folder offers what can be done with a folder', (tester) async {
    await pumpBrowser(tester);
    await rightClick(tester, 'badusb');

    expect(menu(tester), [
      l10nGlobal.fmRename,
      l10nGlobal.fmCopy,
      l10nGlobal.fmMove,
      l10nGlobal.fmDownload,
      l10nGlobal.commonDelete,
    ]);

    await closeDevice(tester, device);
  });

  // A tile has no editor, and Rename there renamed the file to its own name.
  testWidgets('a tile offers the same but for Rename', (tester) async {
    await pumpBrowser(tester, grid: true);
    final tile = await rightClick(tester, 'notes.txt');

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

    await closeDevice(tester, device);
  });

  // Files land in the folder all through an upload, and each moves the rows
  // after it.
  group('while a menu is open', () {
    Future<void> openThen(WidgetTester tester, void Function() change) async {
      await pumpBrowser(tester);
      await rightClick(tester, 'notes.txt');
      change();
      await refresh(tester);
    }

    Future<void> openThenMove(WidgetTester tester) async {
      await openThen(tester, () => flipper.names.insert(0, 'landed.txt'));
      expect(find.text('landed.txt'), findsOneWidget);
    }

    testWidgets('a row that moved can still be deleted', (tester) async {
      await openThenMove(tester);
      await tester.tap(find.text(l10nGlobal.commonDelete));
      await settle(tester);

      expect(find.text(l10nGlobal.fmDeleteOne('notes.txt')), findsOneWidget);

      await closeDevice(tester, device);
    });

    // The grid keeps no tile that moved, and the menu is of the one it dropped.
    testWidgets('and so can a tile', (tester) async {
      await pumpBrowser(tester, grid: true);
      await rightClick(tester, 'notes.txt');
      final tile = tester.element(
        find.ancestor(
          of: find.text('notes.txt'),
          matching: find.byType(FileGridTile),
        ),
      );
      flipper.names.insert(0, 'landed.txt');
      await refresh(tester);
      expect(tile.mounted, isFalse, reason: 'premise: it was built anew');

      await tester.tap(find.text(l10nGlobal.commonDelete));
      await settle(tester);

      expect(find.text(l10nGlobal.fmDeleteOne('notes.txt')), findsOneWidget);

      await closeDevice(tester, device);
    });

    testWidgets('a row that moved can be renamed', (tester) async {
      await openThenMove(tester);
      await tester.tap(find.text(l10nGlobal.fmRename));
      await settle(tester);

      expect(find.widgetWithText(TextField, 'notes.txt'), findsOneWidget);

      await closeDevice(tester, device);
    });

    testWidgets('a row whose file went opens no editor', (tester) async {
      await openThen(tester, () => flipper.names[0] = 'other.txt');
      expect(find.text('notes.txt'), findsNothing);
      await tester.tap(find.text(l10nGlobal.fmRename));
      await settle(tester);

      expect(tester.takeException(), isNull);
      expect(editor, findsNothing);

      await closeDevice(tester, device);
    });
  });

  testWidgets('a name being typed survives a file that lands', (tester) async {
    await pumpBrowser(tester);
    await rightClick(tester, 'notes.txt');
    await tester.tap(find.text(l10nGlobal.fmRename));
    await settle(tester);
    await tester.enterText(editor, 'better.txt');

    flipper.names.insert(0, 'landed.txt');
    await refresh(tester);

    expect(find.text('landed.txt'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'better.txt'), findsOneWidget);

    await closeDevice(tester, device);
  });

  // The offered name was kept, so nothing had been renamed since it was asked
  // for, and asking again changed nothing.
  testWidgets('a file just made can be renamed from the selection', (
    tester,
  ) async {
    flipper.onWrite = () => flipper.names.add('new.txt');
    await pumpBrowser(tester);
    await tester.tap(find.byIcon(Icons.add));
    await settle(tester);
    await tester.tap(find.text(l10nGlobal.fmNewFile));
    await settle(tester);
    expect(editor, findsOneWidget, reason: 'premise: it is made, and named');
    await tester.tap(find.byIcon(Icons.close_rounded));
    await settle(tester);
    expect(editor, findsNothing, reason: 'premise: under the name offered');

    // By way of the folder: a long press on a file here starts a drag.
    await tester.longPress(find.text('badusb'));
    await settle(tester);
    await tester.tap(find.text('new.txt'));
    await tester.tap(find.text('badusb'));
    await settle(tester);
    expect(find.text(l10nGlobal.selectedCount(1)), findsOneWidget);
    await rightClick(tester, 'new.txt');
    await tester.tap(find.text(l10nGlobal.fmRename));
    await settle(tester);

    expect(find.widgetWithText(TextField, 'new.txt'), findsOneWidget);

    await closeDevice(tester, device);
  });

  testWidgets('and stays in its folder', (tester) async {
    await pumpBrowser(tester);
    await rightClick(tester, 'notes.txt');
    await tester.tap(find.text(l10nGlobal.fmRename));
    await settle(tester);
    await tester.enterText(editor, 'better.txt');

    await tester.tap(find.text('badusb'));
    await settle(tester);

    // The one file in there, and not the two entries of the folder left.
    expect(find.byType(FileTableRow), findsOneWidget, reason: 'premise');
    expect(find.text('notes.txt'), findsOneWidget);
    expect(editor, findsNothing);

    await closeDevice(tester, device);
  });

  group('a file still being uploaded opens nothing', () {
    final entry = RemoteEntry(
      path: '/ext/half.sub',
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
          cols: const [(col: FileCol('Name', 0), width: null)],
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
        await rightClick(tester, 'half.sub');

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

      await rightClick(tester, 'badusb');

      // In the order the menu of the entry alone has.
      expect(menu(tester), [
        if (!grid) l10nGlobal.fmRename,
        l10nGlobal.fmCopy,
        l10nGlobal.fmMove,
        l10nGlobal.fmDownload,
        l10nGlobal.commonDelete,
      ]);
      if (!grid) {
        await tester.tap(find.text(l10nGlobal.fmRename));
        await settle(tester);
        expect(find.widgetWithText(TextField, 'badusb'), findsOneWidget);
        expect(find.text(l10nGlobal.selectedCount(1)), findsNothing);
      }

      await closeDevice(tester, device);
    });

    testWidgets('a selected $where opens it on the whole selection', (
      tester,
    ) async {
      await pumpBrowser(tester, grid: grid);
      await selectAll(tester);

      await rightClick(tester, 'notes.txt');
      final offered = menu(tester);
      expect(offered, [
        l10nGlobal.fmCopy,
        l10nGlobal.fmMove,
        l10nGlobal.fmDownload,
        l10nGlobal.commonDelete,
      ]);
      // The app bar's sheet offers the same, and on a phone it is the only way
      // to them.
      await shutMenu(tester);
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await settle(tester);
      expect(sheet(tester), offered);
      await tester.tap(find.text(l10nGlobal.commonDelete));
      await settle(tester);

      expect(find.text(l10nGlobal.fmDeleteMany(2)), findsOneWidget);

      await closeDevice(tester, device);
    });

    testWidgets('and what is picked there is done to all of it, by a $where', (
      tester,
    ) async {
      await pumpBrowser(tester, grid: grid);
      for (final (action, banner) in [
        (l10nGlobal.fmCopy, l10nGlobal.fmCopying),
        (l10nGlobal.fmMove, l10nGlobal.fmMoving),
      ]) {
        await selectAll(tester);
        await rightClick(tester, 'notes.txt');
        await tester.tap(find.text(action));
        await settle(tester);
        expect(
          find.textContaining('$banner ${l10nGlobal.fmItemCount(2)}'),
          findsOneWidget,
        );
      }

      await closeDevice(tester, device);
    });

    testWidgets('and a $where outside the selection opens it on itself', (
      tester,
    ) async {
      await pumpBrowser(tester, grid: grid);
      await tester.longPress(find.text('badusb'));
      await settle(tester);

      await rightClick(tester, 'notes.txt');
      // And leaves the selection as it was.
      expect(find.text(l10nGlobal.selectedCount(1)), findsOneWidget);
      await tester.tap(find.text(l10nGlobal.commonDelete));
      await settle(tester);

      expect(find.text(l10nGlobal.fmDeleteOne('notes.txt')), findsOneWidget);

      await closeDevice(tester, device);
    });
  }

  testWidgets('a column stands under its header', (tester) async {
    await pumpBrowser(tester);

    expect(
      tester.getTopLeft(find.text(l10nGlobal.typeExtFile('TXT'))).dx,
      tester.getTopLeft(find.text('TYPE')).dx,
    );
    expect(
      tester.getTopRight(find.text('64B')).dx,
      tester.getTopRight(find.text('SIZE')).dx,
    );
    // And the name has what the two fixed ones leave of the 800.
    expect(tester.getSize(find.text('notes.txt')).width, greaterThan(400));

    await closeDevice(tester, device);
  });

  testWidgets('a label too long for a menu wraps in it', (tester) async {
    await tester.pumpWidget(
      wrapWithDevice(
        const Center(
          child: SizedBox(
            width: 160,
            child: MenuLine(
              icon: Icons.edit,
              label: 'A label that a translation has made longer than the menu',
            ),
          ),
        ),
        device,
      ),
    );

    expect(tester.takeException(), isNull);
    final label = tester.getSize(find.byType(Text));
    expect(label.height, greaterThan(28), reason: 'on more than one line');

    await closeDevice(tester, device);
  });
}
