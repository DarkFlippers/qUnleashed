// A rename or a move in Files never replaces a file without a question. #725
//
// The firmware's rename deletes the file that has the new name and then copies
// the old one there. The app sent it without asking whether the name was taken.
// Each case here ends in what is left on the card.
import 'dart:io' as io;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/archive/browser/controller.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/archive/browser/widgets/file_table.dart';
import 'package:qunleashed/pages/archive/browser/widgets/replace_dialog.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'card_flipper.dart';
import 'documents_root_fakes.dart';
import 'firmware_fixture.dart';

void main() {
  late CardFlipper card;

  setUp(() {
    useStubPathProvider(StubPathProvider());
    SharedPreferences.setMockInitialValues({});
    holdDragAndDropPlugin();
    card = CardFlipper({
      '/ext/gate.sub': 'gate',
      '/ext/Garage.sub': 'garage',
      '/ext/old/gate.sub': 'old gate',
      '/ext/old/GARAGE.sub': 'old garage',
      '/ext/.int/keys.txt': 'keys',
    });
  });

  group('on the page', () {
    /// Shows [folder], runs [body] and takes the page down again.
    Future<void> browse(
      WidgetTester tester,
      String folder,
      Future<void> Function() body,
    ) async {
      final (device, _) = mountedDevice();
      await tester.pumpWidget(
        wrapWithDevice(
          FileManagerPage(client: card, initialPath: folder),
          device,
        ),
      );
      await settle(tester);
      await body();
      await closeDevice(tester, device);
    }

    Future<void> tap(WidgetTester tester, Finder what) async {
      await tester.tap(what);
      await settle(tester);
      await settle(tester);
    }

    Future<void> open(WidgetTester tester, String folder) =>
        tap(tester, find.widgetWithText(FileTableRow, folder));

    Future<void> pick(WidgetTester tester, String name, String action) async {
      await tester.tapAt(
        tester.getCenter(find.text(name)),
        buttons: kSecondaryMouseButton,
      );
      await settle(tester);
      await tap(tester, find.text(action));
    }

    Future<void> rename(WidgetTester tester, String name, String to) async {
      await pick(tester, name, l10nGlobal.fmRename);
      await tester.enterText(
        find.descendant(
          of: find.byType(FileTableRow),
          matching: find.byType(TextField),
        ),
        to,
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
    }

    Future<void> moveTo(WidgetTester tester, String name, String folder) async {
      await pick(tester, name, l10nGlobal.fmMove);
      await open(tester, folder);
      await tap(tester, find.text(l10nGlobal.fmPasteHere));
    }

    for (final taken in ['Garage.sub', 'garage.SUB']) {
      testWidgets('a rename to $taken, which is taken, is refused', (
        tester,
      ) async {
        await browse(tester, '/ext', () async {
          await rename(tester, 'gate.sub', taken);

          expect(held(card, '/ext'), {
            'gate.sub': 'gate',
            'Garage.sub': 'garage',
          });
          expect(card.renames, isEmpty);
          expect(
            find.textContaining(l10nGlobal.fmConflictRenameTaken),
            findsOneWidget,
          );
        });
      });
    }

    testWidgets('a rename that changes only the case is made', (tester) async {
      await browse(tester, '/ext', () async {
        await rename(tester, 'gate.sub', 'Gate.sub');

        expect(held(card, '/ext'), {
          'Gate.sub': 'gate',
          'Garage.sub': 'garage',
        });
      });
    });

    testWidgets('a rename is not sent when the Flipper does not say', (
      tester,
    ) async {
      await browse(tester, '/ext', () async {
        card.silent.add('/ext/new.sub');
        await rename(tester, 'gate.sub', 'new.sub');

        expect(card.renames, isEmpty);
        expect(find.textContaining(l10nGlobal.fmRenameFailed), findsOneWidget);
      });
    });

    for (final (name, there) in [
      ('gate.sub', 'gate.sub'),
      ('Garage.sub', 'GARAGE.sub'),
    ]) {
      testWidgets('$name is moved over $there only when told to', (
        tester,
      ) async {
        await browse(tester, '/ext', () async {
          final before = {...card.files};
          await moveTo(tester, name, 'old');
          expect(find.byType(ReplaceFilesDialog), findsOneWidget);
          expect(card.files, before);

          await tap(tester, find.text(l10nGlobal.fmConflictReplace));

          expect(held(card, '/ext'), isNot(contains(name)));
          expect(held(card, '/ext/old')[there], before['/ext/$name']);
        });
      });

      testWidgets('$name stays when $there is kept', (tester) async {
        await browse(tester, '/ext', () async {
          final before = {...card.files};
          await moveTo(tester, name, 'old');
          await tap(tester, find.text(l10nGlobal.fmConflictSkip));

          expect(card.files, before);
        });
      });
    }

    testWidgets('a move to a free name is a rename, with no question', (
      tester,
    ) async {
      card.files.remove('/ext/old/gate.sub');
      await browse(tester, '/ext', () async {
        await moveTo(tester, 'gate.sub', 'old');

        expect(find.byType(ReplaceFilesDialog), findsNothing);
        expect(card.renames, ['/ext/gate.sub > /ext/old/gate.sub']);
        expect(card.writes, 0);
      });
    });

    // The same folder, so "Replace" would write the file onto itself and then
    // delete it.
    testWidgets('a file moved from /int to /ext/.int is left alone', (
      tester,
    ) async {
      await browse(tester, '/int', () async {
        // Sorted by type, the header is too wide for the test font in `/`,
        // which holds only folders.
        await tap(tester, find.text(l10nGlobal.colNameFolder.toUpperCase()));
        await pick(tester, 'keys.txt', l10nGlobal.fmMove);
        await tap(tester, find.byIcon(Icons.home_filled));
        await open(tester, 'ext');
        await open(tester, '.int');
        await tap(tester, find.text(l10nGlobal.fmPasteHere));

        expect(find.byType(ReplaceFilesDialog), findsNothing);
        expect(card.renames, isEmpty);
        expect(held(card, '/ext/.int'), {'keys.txt': 'keys'});
        expect(
          find.textContaining(l10nGlobal.fmMoveFailedCount(1)),
          findsOneWidget,
        );
      });
    });

    testWidgets('a move is not made into a folder that cannot be read', (
      tester,
    ) async {
      await browse(tester, '/ext', () async {
        final before = {...card.files};
        await pick(tester, 'gate.sub', l10nGlobal.fmMove);
        await open(tester, 'old');
        card.silent.addAll(['/ext/old', '/ext/old/gate.sub']);
        await tap(tester, find.text(l10nGlobal.fmPasteHere));

        expect(card.files, before);
        expect(
          find.textContaining(l10nGlobal.fmMoveFailedCount(1)),
          findsOneWidget,
        );
      });
    });
  });

  group('the controller', () {
    late FileManagerController ctrl;

    setUp(() {
      ctrl = FileManagerController(client: card);
      addTearDown(ctrl.dispose);
    });

    RemoteEntry folder(String path) =>
        RemoteEntry(path: path, size: 0, isDir: true);

    /// A file on this computer, called [name].
    Future<String> local(String name) async {
      final file = io.File('${useTempRoot().path}/$name');
      await file.writeAsString('new');
      return file.path;
    }

    /// Answers every question with [choice], and notes what it was about.
    final asked = <String>[];
    ConflictResolver answer(ConflictChoice choice) {
      asked.clear();
      return (_, _, conflicts) async {
        asked.addAll(conflicts.map((c) => c.name));
        return ConflictResolution(
          choices: [for (final _ in conflicts) choice],
          skipIdentical: false,
        );
      };
    }

    test('asks before an upload replaces a name in another case', () async {
      final before = {...card.files};
      await ctrl.uploadLocal(
        [await local('garage.sub')],
        into: '/ext',
        resolve: answer(const ConflictChoice.skip()),
      );

      expect(asked, ['garage.sub']);
      expect(card.files, before);
    });

    test('uploads nothing into a folder it cannot read', () async {
      card.silent.add('/ext');

      await expectLater(
        ctrl.uploadLocal([await local('gate.sub')], into: '/ext'),
        throwsStateError,
      );
      expect(card.writes, 0);
    });

    for (final (what, silent) in [
      ('the folder it goes into', '/ext/old'),
      ('a folder it is merged with', '/ext/old/set'),
      ('a folder below that', '/ext/old/set/deep'),
    ]) {
      test('moves no folder when it cannot read $what', () async {
        card
          ..files['/ext/set/deep/a.sub'] = 'new'
          ..files['/ext/old/set/deep/a.sub'] = 'old'
          ..silent.add(silent);
        final before = {...card.files};
        final failed = await ctrl.copyInto(
          [folder('/ext/set')],
          into: '/ext/old',
          move: true,
          resolve: answer(const ConflictChoice.replace()),
        );

        expect(failed, 1);
        expect(card.files, before);
        expect(ctrl.lastFailure, contains('no answer about $silent'));
      });
    }

    test('asks about a file deep in a folder that is merged', () async {
      card
        ..files['/ext/set/Deep/a.sub'] = 'new'
        ..files['/ext/old/SET/deep/A.sub'] = 'old';
      final before = {...card.files};
      await ctrl.copyInto(
        [folder('/ext/set')],
        into: '/ext/old',
        move: true,
        resolve: answer(const ConflictChoice.skip()),
      );

      expect(asked, ['set/Deep/a.sub']);
      expect(card.files, before);
    });

    test('moves no folder into itself by its other name', () async {
      card.files['/ext/.int/set/deep/a.sub'] = 'a';
      final before = {...card.files};
      final failed = await ctrl.copyInto(
        [folder('/ext/.int/set')],
        into: '/int/set/deep',
        move: true,
      );

      expect(failed, 1);
      expect(card.files, before);
      expect(ctrl.lastFailure, l10nGlobal.fmMoveIntoItself);
    });
  });
}
