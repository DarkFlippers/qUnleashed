// A rename, a move or an upload in Files never replaces a file without a
// question. #725, #861
//
// The firmware's rename deletes the file that has the new name and then copies
// the old one there. The app sent it without asking whether the name was taken.
// Each case here ends in what is left on the card.
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/path.dart';
import 'package:qunleashed/pages/archive/browser/controller.dart';
import 'package:qunleashed/pages/archive/browser/page.dart';
import 'package:qunleashed/pages/archive/browser/widgets/file_table.dart';
import 'package:qunleashed/pages/archive/browser/widgets/replace_dialog.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'archive_fakes.dart';
import 'card_flipper.dart';
import 'documents_root_fakes.dart';
import 'file_browser_actions.dart';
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

    Future<void> open(WidgetTester tester, String folder) =>
        tap(tester, find.widgetWithText(FileTableRow, folder));

    Future<void> rename(WidgetTester tester, String name, String to) async {
      await pick(tester, name, l10nGlobal.fmRename);
      await tester.enterText(nameEditor, to);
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
          expect(find.text(l10nGlobal.fmMovedMany(1)), findsOneWidget);
        });
      });

      testWidgets('$name stays when $there is kept', (tester) async {
        await browse(tester, '/ext', () async {
          final before = {...card.files};
          await moveTo(tester, name, 'old');
          await tap(tester, find.text(l10nGlobal.fmConflictSkip));

          expect(card.files, before);
          for (final count in [0, 1]) {
            expect(find.text(l10nGlobal.fmMovedMany(count)), findsNothing);
          }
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

    testWidgets('a file moved over the same one is deleted where it was', (
      tester,
    ) async {
      card.files['/ext/old/gate.sub'] = 'gate';
      await browse(tester, '/ext', () async {
        await moveTo(tester, 'gate.sub', 'old');
        await tap(tester, find.text(l10nGlobal.fmConflictReplace));

        expect(held(card, '/ext'), {'Garage.sub': 'garage'});
        expect(held(card, '/ext/old')['gate.sub'], 'gate');
        expect(card.writes, 0);
        expect(find.text(l10nGlobal.fmMovedMany(1)), findsOneWidget);
      });
    });

    testWidgets('a new name is not one that is there or arrives with it', (
      tester,
    ) async {
      card.files.addAll({
        '/ext/set/gate.sub': 'one',
        '/ext/set/Gate (2).sub': 'two',
        '/ext/old/set/gate.sub': 'old',
        '/ext/old/set/GATE (3).sub': 'three',
      });
      await browse(tester, '/ext', () async {
        await moveTo(tester, 'set', 'old');
        await tap(tester, find.text(l10nGlobal.fmRename));
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester);
        await settle(tester);

        expect(held(card, '/ext/old/set'), {
          'gate.sub': 'old',
          'Gate (2).sub': 'two',
          'GATE (3).sub': 'three',
          'gate (4).sub': 'one',
        });
      });
    });

    // The same folder by its other name, so "Replace" would write the file
    // onto itself and then delete it.
    for (final (from, name, to) in [
      ('/int', 'keys.txt', ['ext', '.int']),
      ('/any', 'gate.sub', ['ext']),
      ('/ext', 'gate.sub', ['any']),
      ('/ext', 'gate.sub', ['ext']),
    ]) {
      testWidgets('$name moved from $from to ${to.join('/')} is left alone', (
        tester,
      ) async {
        final before = {...card.files};
        await browse(tester, from, () async {
          // Sorted by type, the header is too wide for the test font in `/`,
          // which holds only folders.
          await tap(tester, find.text(l10nGlobal.colNameFolder.toUpperCase()));
          await pick(tester, name, l10nGlobal.fmMove);
          await tap(tester, find.byIcon(Icons.home_filled));
          for (final folder in to) {
            await open(tester, folder);
          }
          await tap(tester, find.text(l10nGlobal.fmPasteHere));

          expect(find.byType(ReplaceFilesDialog), findsNothing);
          expect(card.renames, isEmpty);
          expect(card.files, before);
          expect(
            find.textContaining(l10nGlobal.fmConflictRenameTaken),
            findsOneWidget,
          );
        });
      });
    }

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
    ConflictResolver answer(
      ConflictChoice choice, {
      bool skipIdentical = false,
    }) {
      asked.clear();
      return (_, _, conflicts) async {
        asked.addAll(conflicts.map((c) => c.name));
        return ConflictResolution(
          choices: [for (final _ in conflicts) choice],
          skipIdentical: skipIdentical,
        );
      };
    }

    /// What is on screen at each write: files with their size, and folders.
    List<List<String>> rowsAtEachWrite() {
      final rows = <List<String>>[];
      card.onWrite = () => rows.add([
        for (final RemoteEntry(:name, :size, :isDir) in ctrl.entries)
          isDir ? '$name/' : '$name $size',
      ]);
      return rows;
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

    test('and before one with a dot after it, which the card drops', () async {
      final before = {...card.files};
      await ctrl.uploadLocal(
        [await local('gate.sub.')],
        into: '/ext',
        resolve: answer(const ConflictChoice.skip()),
      );

      expect(asked, ['gate.sub']);
      expect(card.files, before);
    }, skip: io.Platform.isWindows ? 'Windows drops it too' : null);

    // Files of one name can come from several folders, and to the card `gate`
    // and `Gate` are one name too. Each used to be written over the one before,
    // and all were counted as uploaded. One with the name of a folder failed.
    // #861
    group('keeps every file of one name', () {
      late List<List<String>> rows;

      setUp(() {
        card.files.clear();
        rows = rowsAtEachWrite();
      });

      /// Makes [files] on this computer, each holding its own path, and uploads
      /// them. With [chosen] it uploads those instead, files or whole folders.
      Future<({int files, int failed})> upload(
        List<String> files, {
        List<String>? chosen,
        ConflictResolver? resolve,
      }) async {
        final root = useTempRoot().path;
        for (final path in files) {
          io.File('$root/$path')
            ..createSync(recursive: true)
            ..writeAsStringSync(path);
        }
        return ctrl.uploadLocal(
          [for (final path in chosen ?? files) '$root/$path'],
          into: '/ext',
          resolve: resolve,
        );
      }

      test('chosen in several folders', () async {
        expect(await upload(['1/gate.sub', '2/gate.sub', '3/a/Gate.sub']), (
          files: 3,
          failed: 0,
        ));
        expect(card.files, {
          '/ext/gate.sub': '1/gate.sub',
          '/ext/gate (2).sub': '2/gate.sub',
          '/ext/Gate (3).sub': '3/a/Gate.sub',
        });
        expect(rows.last, [
          'gate (2).sub 10',
          'Gate (3).sub 12',
          'gate.sub 10',
        ]);
      });

      test('in two folders that are one on the Flipper', () async {
        expect(
          await upload(
            ['1/keys/gate.sub', '2/keys/gate.sub', '2/keys/door.sub'],
            chosen: ['1/keys', '2/keys'],
          ),
          (files: 3, failed: 0),
        );
        expect(card.files, {
          '/ext/keys/gate.sub': '1/keys/gate.sub',
          '/ext/keys/gate (2).sub': '2/keys/gate.sub',
          '/ext/keys/door.sub': '2/keys/door.sub',
        });
        expect(rows.last, ['keys/']);
      });

      test('with a dot at its start', () async {
        await upload(['1/.gitkeep', '2/.gitkeep']);
        expect(card.files, {
          '/ext/.gitkeep': '1/.gitkeep',
          '/ext/.gitkeep (2)': '2/.gitkeep',
        });
      });

      test('with a dot or a space at its end, which the card drops', () async {
        expect(
          await upload(
            ['1/gate.sub', '2/gate.sub.', '3/keys/a.sub', '4/keys./a.sub '],
            chosen: ['1/gate.sub', '2/gate.sub.', '3/keys', '4/keys.'],
          ),
          (files: 4, failed: 0),
        );
        expect(card.files, {
          '/ext/gate.sub': '1/gate.sub',
          '/ext/gate (2).sub': '2/gate.sub.',
          '/ext/keys/a.sub': '3/keys/a.sub',
          '/ext/keys/a (2).sub': '4/keys./a.sub ',
        });
      }, skip: io.Platform.isWindows ? 'Windows drops them too' : null);

      for (final (what, files, chosen, there) in [
        (
          'a file that is chosen after it',
          ['1/gate.sub', '2/gate.sub', '3/gate (2).sub'],
          null,
          {
            '/ext/gate.sub': '1/gate.sub',
            '/ext/gate (3).sub': '2/gate.sub',
            '/ext/gate (2).sub': '3/gate (2).sub',
          },
        ),
        (
          'a folder',
          ['1/keys', '2/keys', '3/Keys (2)/a.sub'],
          ['1/keys', '2/keys', '3/Keys (2)'],
          {
            '/ext/keys': '1/keys',
            '/ext/keys (3)': '2/keys',
            '/ext/Keys (2)/a.sub': '3/Keys (2)/a.sub',
          },
        ),
      ]) {
        test('without the number of $what', () async {
          expect(await upload(files, chosen: chosen), (files: 3, failed: 0));
          expect(card.files, there);
        });
      }

      for (final (first, chosen) in [
        ('the file', ['1/keys', '2/Keys']),
        ('the folder', ['2/Keys', '1/keys']),
      ]) {
        test('when one is a folder, and $first is chosen first', () async {
          expect(await upload(['1/keys', '2/Keys/gate.sub'], chosen: chosen), (
            files: 2,
            failed: 0,
          ));
          expect(card.files, {
            '/ext/keys (2)': '1/keys',
            '/ext/Keys/gate.sub': '2/Keys/gate.sub',
          });
          expect(rows.last, ['Keys/', 'keys (2) 6']);
        });
      }

      // As after a lost connection.
      test('once, when they are sent again', () async {
        final files = ['1/gate.sub', '2/gate.sub'];
        await upload(files);
        final sent = {...card.files};

        expect(
          await upload(
            files,
            resolve: answer(
              const ConflictChoice.replace(),
              skipIdentical: true,
            ),
          ),
          (files: 0, failed: 0),
        );
        expect(asked, ['gate.sub', 'gate (2).sub']);
        expect(card.files, sent);
      });

      test('when a new name is asked for', () async {
        card.files.addAll({'/ext/gate.sub': 'old', '/ext/Door.sub': 'old'});
        late List<FileConflict> questions;

        await upload(
          ['1/keys', '2/keys/a.sub', '3/gate.sub', '4/gate.sub'],
          chosen: ['1/keys', '2/keys', '3/gate.sub', '4/gate.sub'],
          resolve: (_, _, conflicts) async {
            questions = conflicts;
            return null;
          },
        );
        expect(questions.single.name, 'gate.sub');
        expect(
          questions.single.siblings,
          containsAll(['door.sub', 'gate (2).sub', 'keys (2)']),
        );
      });
    });

    test('uploads nothing into a folder it cannot read', () async {
      card.silent.add('/ext');
      final file = await local('gate.sub');

      expect(await ctrl.uploadLocal([file, file], into: '/ext'), (
        files: 0,
        failed: 2,
      ));
      expect(card.writes, 0);
      expect(ctrl.lastFailure, contains('no answer about /ext'));
    });

    test('uploads the other items when it cannot read a folder that one goes '
        'into', () async {
      final folder = io.File(await local('a.sub')).parent;
      io.File('${folder.path}/deep/gate.sub')
        ..createSync(recursive: true)
        ..writeAsStringSync('new');
      final file = await local('b.sub');
      final name = basename(folder.path.replaceAll(r'\', '/'));
      card
        ..files['/ext/$name/deep/gate.sub'] = 'old'
        ..silent.add('/ext/$name/deep');

      expect(await ctrl.uploadLocal([folder.path, file], into: '/ext'), (
        files: 1,
        failed: 1,
      ));
      expect(held(card, '/ext/$name'), isEmpty);
      expect(held(card, '/ext/$name/deep'), {'gate.sub': 'old'});
      expect(held(card, '/ext')['b.sub'], 'new');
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
        final moved = await ctrl.copyInto(
          [folder('/ext/set')],
          into: '/ext/old',
          move: true,
          resolve: answer(const ConflictChoice.replace()),
        );

        expect(moved.failed, 1);
        expect(card.files, before);
        expect(ctrl.lastFailure, contains('no answer about $silent'));
      });
    }

    test('counts every item when it cannot read where they go', () async {
      card.silent.add('/ext/old');
      final before = {...card.files};
      final moved = await ctrl.copyInto(
        [
          for (final name in ['gate.sub', 'Garage.sub'])
            RemoteEntry(path: '/ext/$name', size: 4, isDir: false),
        ],
        into: '/ext/old',
        move: true,
      );

      expect(moved.failed, 2);
      expect(card.files, before);
    });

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
      card
        ..files['/ext/.int/set/deep/a.sub'] = 'a'
        ..silent.add('/int/set/deep');
      final before = {...card.files};
      final moved = await ctrl.copyInto(
        [folder('/ext/.int/set')],
        into: '/int/set/deep',
        move: true,
      );

      expect(moved.failed, 1);
      expect(card.files, before);
      expect(ctrl.lastFailure, l10nGlobal.fmMoveIntoItself);
    });

    // To the Flipper `/any/set` and `/ext/set` are different folders, so it
    // would start copying the folder into itself.
    test('sends no rename of a folder into itself by its other name', () async {
      card.files['/ext/set/deep/a.sub'] = 'a';
      final before = {...card.files};
      final moved = await ctrl.moveInto([
        folder('/any/set'),
      ], into: '/ext/set/deep');

      expect(moved.failed, 1);
      expect(card.renames, isEmpty);
      expect(card.files, before);
      expect(ctrl.lastFailure, l10nGlobal.fmMoveIntoItself);
    });

    for (final move in [false, true]) {
      test('has a row for each item of a ${move ? 'move' : 'copy'}', () async {
        card.files['/ext/old/set/a.sub'] = 'a';
        final rows = rowsAtEachWrite();
        await ctrl.copyInto(
          [
            folder('/ext/old/set'),
            RemoteEntry(path: '/ext/old/gate.sub', size: 8, isDir: false),
          ],
          into: '/ext',
          move: move,
          resolve: answer(const ConflictChoice.replace()),
        );
        expect(rows, [
          ['set/'],
          ['set/', 'gate.sub 8'],
        ]);
      });
    }

    test('copies a file over the same one by leaving both', () async {
      card.files['/ext/old/gate.sub'] = 'gate';
      final before = {...card.files};
      final copied = await ctrl.copyInto(
        [RemoteEntry(path: '/ext/gate.sub', size: 4, isDir: false)],
        into: '/ext/old',
        move: false,
        resolve: answer(const ConflictChoice.replace(), skipIdentical: true),
      );

      expect(copied, (failed: 0, skipped: 0));
      expect(card.files, before);
      expect(card.writes, 0);
    });

    test('writes a file over the same one when told not to compare', () async {
      card.files['/ext/old/gate.sub'] = 'gate';
      await ctrl.copyInto(
        [RemoteEntry(path: '/ext/gate.sub', size: 4, isDir: false)],
        into: '/ext/old',
        move: false,
        resolve: answer(const ConflictChoice.replace()),
      );

      expect(card.writes, 1);
    });

    test('copies no file into the folder it is in', () async {
      card.silent.add('/ext');
      final copied = await ctrl.copyInto(
        [RemoteEntry(path: '/ext/gate.sub', size: 4, isDir: false)],
        into: '/ext',
        move: false,
        resolve: answer(const ConflictChoice.replace()),
      );

      expect(copied.failed, 1);
      expect(asked, isEmpty);
      expect(card.writes, 0);
      expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
    });

    test('asks only about the files whose name is taken', () async {
      card.files['/ext/free.sub'] = 'free';
      final moved = await ctrl.moveInto(
        [
          for (final name in ['gate.sub', 'free.sub'])
            RemoteEntry(path: '/ext/$name', size: 4, isDir: false),
        ],
        into: '/ext/old',
        resolve: answer(const ConflictChoice.skip()),
      );

      expect(moved, (failed: 0, skipped: 1));
      expect(asked, ['gate.sub']);
      expect(card.renames, ['/ext/free.sub > /ext/old/free.sub']);
      expect(held(card, '/ext/old')['gate.sub'], 'old gate');
    });

    // The files land in the folder that is deleted once they are moved out.
    test('keeps what a move puts into the folder it comes from', () async {
      card.files['/ext/a/a/a/y.sub'] = 'y';
      await ctrl.moveInto([folder('/ext/a/a')], into: '/ext');

      expect(held(card, '/ext/a/a'), {'y.sub': 'y'});
    });

    test('keeps a file it was not shown when it moves a folder', () async {
      card.files.addAll({
        '/ext/set/deep/a.sub': 'a',
        '/ext/set/ключ.sub': 'key',
        '/ext/old/set/b.sub': 'b',
      });
      final moved = await ctrl.moveInto([folder('/ext/set')], into: '/ext/old');

      expect(moved.failed, 1);
      expect(held(card, '/ext/old/set/deep'), {'a.sub': 'a'});
      expect(held(card, '/ext/set'), {'ключ.sub': 'key'});
      expect(ctrl.lastFailure, contains('DIR_NOT_EMPTY'));
    });

    test('moves a folder whole into one of its name', () async {
      card.files.addAll({
        '/ext/set/deep/a.sub': 'a',
        '/ext/old/set/b.sub': 'b',
      });
      final moved = await ctrl.moveInto([folder('/ext/set')], into: '/ext/old');

      expect(moved, (failed: 0, skipped: 0));
      expect(card.has('/ext/set'), isFalse);
      expect(held(card, '/ext/old/set/deep'), {'a.sub': 'a'});
    });

    test('keeps a skipped file where it was when it moves the rest', () async {
      card.files.addAll({
        '/ext/set/a.sub': 'new',
        '/ext/set/b.sub': 'b',
        '/ext/old/set/a.sub': 'old',
      });
      final moved = await ctrl.moveInto(
        [folder('/ext/set')],
        into: '/ext/old',
        resolve: answer(const ConflictChoice.skip()),
      );

      expect(moved, (failed: 0, skipped: 0));
      expect(held(card, '/ext/set'), {'a.sub': 'new'});
      expect(held(card, '/ext/old/set'), {'a.sub': 'old', 'b.sub': 'b'});
    });

    // It has no file whose failed write would keep it.
    test('keeps an empty folder that cannot be made where it goes', () async {
      card.folders.add('/ext/empty');
      final moved = await ctrl.moveInto([folder('/ext/empty')], into: '/');

      expect(moved.failed, 1);
      expect(card.has('/ext/empty'), isTrue);
      expect(ctrl.lastFailure, contains('INVALID_NAME'));
    });

    test('moves no folder onto a file of its name', () async {
      card.files.addAll({'/ext/set/a.sub': 'a', '/ext/old/set': 'file'});
      final before = {...card.files};
      final moved = await ctrl.moveInto([folder('/ext/set')], into: '/ext/old');

      expect(moved.failed, 1);
      expect(card.files, before);
      expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
    });

    test('replaces nothing with nobody to ask', () async {
      final before = {...card.files};

      expect(await ctrl.uploadLocal([await local('gate.sub')], into: '/ext'), (
        files: 0,
        failed: 0,
      ));
      expect(card.files, before);
    });

    test('renames no file to itself by its other name', () async {
      final before = {...card.files};

      expect(await ctrl.rename('/any/gate.sub', '/ext/gate.sub'), isFalse);
      expect(card.files, before);
      expect(ctrl.lastFailure, l10nGlobal.fmConflictRenameTaken);
    });

    test('counts a folder as skipped only when all of it was', () async {
      card.files.addAll({
        '/ext/set/gate.sub': 'new',
        '/ext/old/set/gate.sub': 'old',
      });
      Future<int> skipped() async {
        final copied = await ctrl.copyInto(
          [folder('/ext/set')],
          into: '/ext/old',
          move: false,
          resolve: answer(const ConflictChoice.skip()),
        );
        expect(copied.failed, 0);
        return copied.skipped;
      }

      expect(await skipped(), 1);
      card.files['/ext/set/b.sub'] = 'b';
      expect(await skipped(), 0);
      expect(held(card, '/ext/old/set'), {'gate.sub': 'old', 'b.sub': 'b'});
    });

    test('moves no file onto a folder of its name', () async {
      card.files['/ext/old/a/x.sub'] = 'x';
      card.files['/ext/a'] = 'a';
      final before = {...card.files};
      final moved = await ctrl.copyInto(
        [RemoteEntry(path: '/ext/a', size: 1, isDir: false)],
        into: '/ext/old',
        move: true,
      );

      expect(moved.failed, 1);
      expect(card.files, before);
    });
  });
}
