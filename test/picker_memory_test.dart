// Where a system picker opens, and that every one of them is told.
//
// Users reported that some pickers opened where they had left off and others
// at the root, and both were true: the Flibler folder pick remembered its
// folder, the nine other pickers in the app opened wherever the system put
// them - on Linux, the working directory, which for an app started from a
// launcher is often `/`. `services/storage/picker_memory.dart` gives each
// kind of pick a place that remembers its last folder and starts somewhere
// sensible before it has one.
//
// The rule at the top is what keeps the tenth picker from regressing it: a
// picker call that does not pass `initialDirectory` opens wherever the system
// likes, and nothing else in the suite would notice. A folder pick goes
// through `pickFolder`, which takes a required `place:` and so is held by the
// compiler instead.
import 'dart:async';
import 'dart:io' as io;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/storage/picker_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kept_lines.dart';
import 'ratchet.dart';

/// Every picker call in [unit], and whether it says where to open.
class _PickerVisitor extends RecursiveAstVisitor<void> {
  _PickerVisitor(this.unit);

  final CompilationUnit unit;
  final List<int> all = [];
  final List<int> unplaced = [];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (isPickerCall(node)) {
      final line = unit.lineInfo.getLocation(node.offset).lineNumber;
      all.add(line);
      final where = namedArgument(node.argumentList, 'initialDirectory');
      // Not just "is the argument there". `initialDirectory: null` passed the
      // presence check this used to be, and a mutation run proved it: the
      // literal was dropped into two real pickers and all 2516 tests stayed
      // green. A null is what the call means without the argument at all, so
      // it counts as unplaced.
      //
      // `argumentExpression` and not the argument itself - [namedArgument]
      // answers the `NamedArgument`, so an `is NullLiteral` on that is always
      // false. The first version of this check read that way and the same
      // mutation walked straight through it. The deprecated spelling is the
      // one [namedArgument]'s own doc says to use.
      if (where == null || where.argumentExpression is NullLiteral) {
        unplaced.add(line);
      }
    }
    super.visitMethodInvocation(node);
  }
}

_PickerVisitor _visit(CompilationUnit unit) {
  final visitor = _PickerVisitor(unit);
  unit.accept(visitor);
  return visitor;
}

/// Answers Downloads with [path], or fails when it is null.
class _Downloads extends PathProviderPlatform {
  _Downloads(this.path);

  final String? path;

  @override
  Future<String?> getDownloadsPath() async =>
      path ?? (throw const io.FileSystemException('no known folder'));
}

/// Ten times the limit the case that waits for it passes, and short enough not
/// to hold the suite.
const _late = Duration(seconds: 2);

/// A share whose machine does not answer: the call blocks its isolate.
bool _answersLate(String path) {
  io.sleep(_late);
  return true;
}

bool _refuses(String path) => throw const io.FileSystemException('refused');

/// A folder that exists, whatever the disk says.
class _Exists implements io.Directory {
  _Exists(this.path);

  @override
  final String path;

  @override
  bool existsSync() => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Runs [body] as if on [platform], and puts the platform back after.
Future<T> _on<T>(TargetPlatform platform, Future<T> Function() body) async {
  debugDefaultTargetPlatformOverride = platform;
  try {
    return await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

void main() {
  group('every picker under lib/', () {
    var total = 0;

    test('says where it opens', () {
      final found = countAcrossLib((unit, path) {
        final visit = _visit(unit);
        total += visit.all.length;
        return visit.unplaced;
      });
      expectWithinBudget(
        counted: found.counted,
        budget: const <String, int>{},
        sites: found.sites,
        budgetFile: 'test/picker_memory_test.dart',
        why:
            'A picker with no initialDirectory opens wherever the system '
            'likes - the root, on a Linux desktop - while the others open '
            'where the user left off, which is the inconsistency users '
            'reported. Pass `initialDirectory: await pickerStart(place)` '
            'and, once the pick succeeds, `rememberPickedFile(place, path)`. '
            'A folder pick is `pickFolder(..., place: ...)`, which does both.',
      );
      // The vacuity guard: six picker calls when this went in - ten picker
      // surfaces, the five folder picks sharing one call through `pickFolder`
      // - and a walk that found none would pass the rule above.
      // The floor is exact on purpose: losing a single site to a matcher that
      // stopped matching fails here rather than passing quietly.
      expect(total, greaterThanOrEqualTo(6));
    });

    // The rule's red direction, which nothing exercised. `picker_guard_test`
    // drives its own visitors over synthetic source both ways; this one had
    // only the aggregate, and a matcher loosened by mistake left this file
    // green while two unrelated ratchets caught it.
    test('the rule counts a picker that names no folder, and a null one', () {
      List<int> unplacedIn(String source) => _visit(parseUnit(source)).unplaced;

      expect(
        unplacedIn('f() async => FilePicker.pickFiles();'),
        hasLength(1),
        reason: 'a call with no initialDirectory at all must count',
      );
      expect(
        unplacedIn(
          'f() async => FilePicker.pickFiles(initialDirectory: null);',
        ),
        hasLength(1),
        reason: 'initialDirectory: null is the same call, spelled longer',
      );
      expect(
        unplacedIn("f() async => FilePicker.pickFiles(initialDirectory: 'x');"),
        isEmpty,
        reason: 'a folder that is actually passed must not count',
      );
    });
  });

  group('a folder that cannot be a starting folder', () {
    test('the root is refused, so no picker can be sent there', () {
      expect(
        parseXdgUserDir('XDG_PICTURES_DIR="/"', 'PICTURES', '/home/u'),
        isNull,
        reason: 'the one folder this whole module exists to avoid',
      );
      expect(
        parseXdgUserDir('XDG_PICTURES_DIR="//"', 'PICTURES', '/home/u'),
        isNull,
        reason: 'and it survives the trailing-slash strip',
      );
    });

    test('a path the platform refuses is not a folder, and does not throw', () {
      // `Directory.existsSync` does not merely answer false for anything odd:
      // it throws for a path the platform calls malformed. Measured on
      // Windows 10 with the pinned SDK: `Z:\gone` and an embedded NUL both
      // answer false, while `C:\bad<name>` and `C:\foo:bar\baz` throw
      // `FileSystemException` (`ERROR_INVALID_NAME`). On POSIX the same shape
      // arrives as `EACCES` when a parent directory cannot be searched.
      //
      // Either reaches `_isFolder` from a folder the user picked once, and
      // before it caught, the throw escaped `pickerStart` - whose contract
      // says it never does - and the user got no picker at all.
      //
      // Only the Windows spelling is assertable: a reserved character is not
      // malformed on Linux, and provoking `EACCES` needs a chmod that does
      // nothing when the suite runs as root in a container. So CI, which is
      // Linux, checks the portable half and this machine checks the throw.
      // That is the same split `folder_pick_test.dart` documents for its own
      // platform-only survivors.
      expect(
        isFolderForTest('${io.Directory.current.path}/no/such/folder/here'),
        isFalse,
        reason: 'the ordinary missing-folder answer, on every platform',
      );

      if (!io.Platform.isWindows) return;
      const refused = r'C:\bad<name>';
      expect(
        () => io.Directory(refused).existsSync(),
        throwsA(isA<io.FileSystemException>()),
        reason: 'if this stops throwing, the catch under test is dead code',
      );
      expect(
        isFolderForTest(refused),
        isFalse,
        reason: 'and `_isFolder` turns that throw into an answer',
      );
    });
  });

  // #489: Windows spends half a minute on a share whose machine is off, and
  // that was half a minute of a frozen app.
  group('a folder that may be on the network', () {
    test('is a share by name, or a drive the home folder is not on', () {
      const home = r'C:\Users\u';
      expect(mayBeOnNetwork(r'\\nas\files', home), isTrue);
      expect(mayBeOnNetwork(r'Z:\files', home), isTrue);
      expect(mayBeOnNetwork(r'C:\files', home), isFalse);
      expect(mayBeOnNetwork(r'c:\files', home), isFalse);
      expect(
        mayBeOnNetwork(r'C:\files', null),
        isTrue,
        reason: 'with no home to compare with, the careful answer',
      );
    });

    test('is nothing on Linux or macOS', () {
      expect(mayBeOnNetwork('/mnt/nas', '/home/u'), isFalse);
      expect(mayBeOnNetwork('/mnt/nas', null), isFalse);
      expect(mayBeOnNetwork('', '/home/u'), isFalse);
    });

    test('is not a Windows path that names no drive', () {
      expect(mayBeOnNetwork(r'\files', r'C:\Users\u'), isFalse);
    });

    // On the fake clock, so the seconds cost nothing. A drive may be a disk
    // that is asleep, which takes longer than two of them to wake.
    testWidgets('has two seconds as a share, and ten as a drive', (
      tester,
    ) async {
      final answers = <String, bool>{};
      for (final path in [r'\\nas\files', r'D:\files']) {
        unawaited(
          folderAnswers(
            path,
            check: _answersLate,
          ).then((answer) => answers[path] = answer),
        );
      }

      await tester.pump(const Duration(milliseconds: 1999));
      expect(answers, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(answers, {r'\\nas\files': false});
      await tester.pump(const Duration(milliseconds: 7999));
      expect(answers, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(answers, {r'\\nas\files': false, r'D:\files': false});
    });

    test('is given up on, with the app still running meanwhile', () async {
      recordKeptLines();
      var turns = 0;
      final ticking = Timer.periodic(
        const Duration(milliseconds: 10),
        (_) => turns++,
      );
      addTearDown(ticking.cancel);
      final watch = Stopwatch()..start();

      final answer = await folderAnswers(
        'anything',
        limit: const Duration(milliseconds: 200),
        check: _answersLate,
      );

      expect(answer, isFalse);
      expect(watch.elapsed, lessThan(_late));
      expect(turns, isPositive, reason: 'a blocked isolate runs no timer');
      expect(keptLines.single, contains('did not answer'));
      expect(keptLines.single, isNot(contains('anything')));
      expect(keptLevels, [KeptLevel.caught]);
    });

    test('is used when it answers in time', () async {
      final here = io.Directory.current.path;
      const limit = Duration(minutes: 1);
      expect(await folderAnswers(here, limit: limit), isTrue);
      expect(
        await folderAnswers('$here/no/such/folder', limit: limit),
        isFalse,
      );
    });

    test('and a check that throws is a no', () async {
      expect(await folderAnswers('anything', check: _refuses), isFalse);
    });

    group('and pickerStart', () {
      const share = r'\\nas\files';

      Future<(String?, List<String>)> start(
        PickerPlace place, {
        required bool answer,
      }) async {
        final asked = <String>[];
        final folder = await _on(
          TargetPlatform.windows,
          () => pickerStart(
            place,
            answers: (folder) async {
              asked.add(folder);
              return answer;
            },
          ),
        );
        return (folder, asked);
      }

      test('opens in one that answers', () async {
        SharedPreferences.setMockInitialValues({'picker_last_disk': share});
        final (folder, asked) = await start(PickerPlace.disk, answer: true);
        expect(folder, share);
        expect(asked, [share]);
      });

      test('passes over one that does not', () async {
        SharedPreferences.setMockInitialValues({'picker_last_disk': share});
        final (folder, asked) = await start(PickerPlace.disk, answer: false);
        expect(folder, isNot(share));
        expect(asked, [share], reason: 'and home is asked about here');
      });

      test('asks the same way about the folder a place starts in', () async {
        final original = PathProviderPlatform.instance;
        addTearDown(() => PathProviderPlatform.instance = original);
        PathProviderPlatform.instance = _Downloads(share);
        SharedPreferences.setMockInitialValues({});
        final (folder, asked) = await start(PickerPlace.firmware, answer: true);
        expect(folder, share);
        expect(asked, [share]);
      });
    });

    // The same with nothing standing in for the check. The override stands in for the file
    // system on this isolate only, so a check made on the other one does not
    // reach it: the share is named here if and only if this isolate asked.
    test('is never asked about on the isolate that draws the app', () async {
      const share = r'\\nosuchhost.invalid\share';
      SharedPreferences.setMockInitialValues({'picker_last_disk': share});
      final asked = <String>[];

      final start = await io.IOOverrides.runZoned(
        () => _on(TargetPlatform.windows, () => pickerStart(PickerPlace.disk)),
        createDirectory: (path) {
          asked.add(path);
          return _Exists(path);
        },
      );

      expect(asked, isNotEmpty, reason: 'premise: the override is asked');
      expect(asked, isNot(contains(share)));
      expect(start, asked.single, reason: 'and the next candidate is used');
    });
  });

  group('where a place opens the first time', () {
    test('firmware starts in Downloads, as the system names it', () {
      expect(
        firstFoldersFor(
          PickerPlace.firmware,
          windows: false,
          home: '/home/u',
          downloads: '/home/u/Загрузки',
        ),
        ['/home/u/Загрузки', '/home/u/Downloads', '/home/u'],
      );
    });

    test('and in the conventional Downloads when it does not', () {
      expect(
        firstFoldersFor(
          PickerPlace.firmware,
          windows: true,
          home: r'C:\Users\u',
        ),
        [r'C:\Users\u\Downloads', r'C:\Users\u'],
      );
    });

    test('media and paint start in Pictures', () {
      for (final place in [PickerPlace.media, PickerPlace.paint]) {
        expect(firstFoldersFor(place, windows: false, home: '/Users/u'), [
          '/Users/u/Pictures',
          '/Users/u',
        ], reason: place.name);
      }
    });

    test('Pictures on Linux is whatever user-dirs says first', () {
      expect(
        firstFoldersFor(
          PickerPlace.media,
          windows: false,
          home: '/home/u',
          xdgPictures: '/home/u/Изображения',
        ),
        ['/home/u/Изображения', '/home/u/Pictures', '/home/u'],
      );
    });

    test('Pictures on Windows tries the OneDrive copy too', () {
      expect(
        firstFoldersFor(PickerPlace.paint, windows: true, home: r'C:\Users\u'),
        [
          r'C:\Users\u\Pictures',
          r'C:\Users\u\OneDrive\Pictures',
          r'C:\Users\u',
        ],
      );
    });

    test('disk and flibler start at home, never at the root', () {
      for (final place in [PickerPlace.disk, PickerPlace.flibler]) {
        expect(
          firstFoldersFor(
            place,
            windows: false,
            home: '/home/u',
            downloads: '/home/u/Downloads',
          ),
          ['/home/u'],
          reason: place.name,
        );
      }
    });

    test('with no home there is nothing to offer', () {
      expect(
        firstFoldersFor(PickerPlace.disk, windows: false, home: null),
        isEmpty,
      );
    });
  });

  group('user-dirs.dirs', () {
    const home = '/home/u';

    test(r'a $HOME-relative entry', () {
      expect(
        parseXdgUserDir(
          '# written by xdg-user-dirs-update\n'
              'XDG_DOWNLOAD_DIR="\$HOME/Загрузки"\n'
              'XDG_PICTURES_DIR="\$HOME/Изображения"\n',
          'PICTURES',
          home,
        ),
        '/home/u/Изображения',
      );
    });

    test('an absolute entry, and a trailing slash', () {
      expect(
        parseXdgUserDir('XDG_PICTURES_DIR="/data/pics/"\n', 'PICTURES', home),
        '/data/pics',
      );
    });

    test('an entry equal to home is switched off, not home', () {
      expect(
        parseXdgUserDir('XDG_PICTURES_DIR="\$HOME/"\n', 'PICTURES', home),
        isNull,
      );
    });

    test('a relative entry or a missing one answers null', () {
      expect(
        parseXdgUserDir('XDG_PICTURES_DIR="pics"\n', 'PICTURES', home),
        isNull,
      );
      expect(
        parseXdgUserDir('XDG_MUSIC_DIR="\$HOME/m"\n', 'PICTURES', home),
        isNull,
      );
    });
  });

  group('pickerStart and remembering', () {
    late io.Directory scratch;
    final originalPaths = PathProviderPlatform.instance;

    setUp(() {
      recordKeptLines();
      SharedPreferences.setMockInitialValues({});
      scratch = io.Directory.systemTemp.createTempSync('picker_memory');
    });
    tearDown(() {
      PathProviderPlatform.instance = originalPaths;
      scratch.deleteSync(recursive: true);
    });

    for (final mobile in const [TargetPlatform.android, TargetPlatform.iOS]) {
      test('on ${mobile.name} nothing is passed and nothing is kept', () async {
        await _on(mobile, () async {
          await rememberPickerFolder(PickerPlace.disk, scratch.path);
          expect(await pickerStart(PickerPlace.disk), isNull);
        });
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getKeys(), isEmpty);
      });
    }

    test('a desktop opens where the place was last used', () async {
      final picked = io.File('${scratch.path}/firmware.tgz')..createSync();
      final start = await _on(TargetPlatform.linux, () async {
        await rememberPickedFile(PickerPlace.firmware, picked.path);
        return pickerStart(PickerPlace.firmware);
      });
      expect(start, scratch.path);
      expect(keptLines, isEmpty);
    });

    test('and each place remembers its own', () async {
      final other = io.Directory('${scratch.path}/other')..createSync();
      PathProviderPlatform.instance = _Downloads(other.path);
      final start = await _on(TargetPlatform.linux, () async {
        await rememberPickerFolder(PickerPlace.disk, scratch.path);
        return pickerStart(PickerPlace.firmware);
      });
      expect(start, other.path);
    });

    test('a remembered folder that is gone falls back', () async {
      PathProviderPlatform.instance = _Downloads(scratch.path);
      SharedPreferences.setMockInitialValues({
        'picker_last_firmware': '${scratch.path}/unplugged-drive',
      });
      final start = await _on(
        TargetPlatform.linux,
        () => pickerStart(PickerPlace.firmware),
      );
      expect(start, scratch.path);
    });

    test('Flibler keeps the key it had before this file', () async {
      SharedPreferences.setMockInitialValues({
        'flibler_last_folder': scratch.path,
      });
      final start = await _on(
        TargetPlatform.macOS,
        () => pickerStart(PickerPlace.flibler),
      );
      expect(start, scratch.path);
    });

    test('a system that will not name Downloads is kept, and the pick still '
        'opens', () async {
      PathProviderPlatform.instance = _Downloads(null);
      final start = await _on(
        TargetPlatform.linux,
        () => pickerStart(PickerPlace.firmware),
      );
      // Home/Downloads or home itself, whichever this machine has - never
      // null on a runner with a HOME, and never the root.
      expect(start, isNotNull);
      expect(start, isNot('/'));
      expect(keptLines, hasLength(1));
      expect(keptLines.single, contains('would not name Downloads'));
      expect(keptLevels, [KeptLevel.caught]);
    });
  });
}
