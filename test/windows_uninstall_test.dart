// The app's half of a Windows uninstall: what "also delete settings and
// cache" lists, how the uninstaller is started, and that the packaging files
// agree with both.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/notifications/notification_center.dart';
import 'package:qunleashed/services/storage/documents_root.dart'
    show
        debugUseDocumentsCandidates,
        kAppDocumentsFolderName,
        possibleDocumentsRoots;
import 'package:qunleashed/services/storage/paths.dart';
import 'package:qunleashed/services/windows_setup/installed_copy.dart';
import 'package:qunleashed/services/windows_setup/switches.dart';
import 'package:qunleashed/services/windows_setup/uninstall.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'documents_root_fakes.dart';
import 'kept_lines.dart';

String _join(Directory dir, String name) =>
    '${dir.path}${Platform.pathSeparator}$name';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('qu_uninstall_test_');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  group('appDataToDelete', () {
    late Directory support;
    late Directory temp;

    setUp(() async {
      support = await Directory(_join(root, 'support')).create();
      temp = await Directory(_join(root, 'temp')).create();
    });

    Future<List<String>> collect({List<Directory> keep = const []}) async =>
        (await appDataToDelete(support: support, temp: temp, keep: keep))
          ..sort();

    test('the support folder whole, when it holds no user files', () async {
      await File(_join(support, 'shared_preferences.json')).create();
      await Directory(_join(support, 'http_cache')).create();
      expect(await collect(), [support.path]);
    });

    test('around the user files the fallback put in it', () async {
      // Where the files go when Documents will not open, and where they stay.
      // Kept even when nothing names it, and matched without case: Windows
      // paths do not have one.
      await File(_join(support, 'shared_preferences.json')).create();
      await Directory(_join(support, 'sentry-native')).create();
      await Directory(_join(support, 'QUNLEASHED')).create();
      expect(
        kAppDocumentsFolderName.toLowerCase(),
        'qunleashed',
        reason: 'the folder this test makes is that one',
      );
      expect(await collect(), [
        _join(support, 'sentry-native'),
        _join(support, 'shared_preferences.json'),
      ]);
    });

    test('what the app left in the temporary folder, and only that', () async {
      final ours = [
        for (final name in kAppTempNames) '${name}x',
        kAppUpdateTempName,
      ];
      for (final name in ours) {
        await Directory(_join(temp, name)).create();
      }
      await File(_join(temp, '${kIrDownloadTempPrefix}1.zip')).create();
      // Not the app's, though the names come close; and not the uninstall's
      // own folder, which holds the list and the log while it runs.
      for (final name in [
        'qunleashed',
        'qu_setup_window_test_1',
        'other-app',
        'irdb-1.zip',
        'flipper_fw_1',
        WindowsUninstallController.workDirectoryName,
      ]) {
        await Directory(_join(temp, name)).create();
      }
      await support.delete();
      expect(
        await collect(),
        ([
          for (final name in ours) _join(temp, name),
          _join(temp, '${kIrDownloadTempPrefix}1.zip'),
        ]..sort()),
      );
    });

    test('every temporary name is the app\'s own', () {
      // The temporary folder is every program's: a generic prefix there
      // deletes another program's files with this one's.
      for (final name in kAppTempNames) {
        expect(name, startsWith('qunleashed'));
      }
    });

    test('nothing, when neither folder is there', () async {
      await support.delete();
      await temp.delete();
      expect(await collect(), isEmpty);
    });

    test('around a link the files folder was moved behind', () async {
      // Moved to another drive with a junction left in its place: the link is
      // kept, not listed as a folder of the support folder's to delete.
      final elsewhere = await Directory(_join(root, 'elsewhere')).create();
      await File(_join(elsewhere, 'dump.nfc')).create();
      await Link(_join(support, kAppDocumentsFolderName))
          .create(elsewhere.path);
      await File(_join(support, 'settings.json')).create();
      expect(await collect(), [_join(support, 'settings.json')]);
    });

    test('around a files folder chosen before, by its name alone', () async {
      // A choice since replaced, or one the settings cannot give back: nothing
      // names it, and the folder the app made there is all there is to go by.
      // Kept however deep it is, and what is around it goes at every level.
      final old = await Directory(
        _join(Directory(_join(support, 'backups')), 'old'),
      ).create(recursive: true);
      final files = await Directory(_join(old, 'QUNLEASHED')).create();
      await File(_join(files, 'dump.nfc')).create();
      await File(_join(old, 'cache.bin')).create();
      await File(_join(support, 'backups${Platform.pathSeparator}a.txt'))
          .create();
      await File(_join(support, 'settings.json')).create();
      final irdb = await Directory(_join(temp, '${kIrDownloadTempPrefix}1'))
          .create();
      final inTemp = await Directory(_join(irdb, kAppDocumentsFolderName))
          .create();
      await File(_join(inTemp, 'keys.txt')).create();
      await File(_join(irdb, 'part.zip')).create();
      expect(
        await collect(),
        [
          _join(Directory(_join(support, 'backups')), 'a.txt'),
          _join(old, 'cache.bin'),
          _join(support, 'settings.json'),
          _join(irdb, 'part.zip'),
        ]..sort(),
      );
    });

    group('never the user\'s files, wherever the resolver puts them', () {
      // Through the real [possibleDocumentsRoots], so a change to where the
      // files can go is a change to what is kept.
      Future<List<Directory>> roots({Directory? chosen}) async {
        SharedPreferences.setMockInitialValues({
          if (chosen != null) 'storage.documents.root': chosen.path,
        });
        useStubPathProvider(StubPathProvider(support: support.path));
        final documents = await Directory(_join(root, 'Documents')).create();
        debugUseDocumentsCandidates([documents]);
        addTearDown(() => debugUseDocumentsCandidates(null));
        return possibleDocumentsRoots();
      }

      /// The app's folder in [parent], with a file in it: the app makes the
      /// folder when it first writes there, and only then is there anything
      /// to keep.
      Future<void> filesIn(Directory parent) async {
        final files = await Directory(_join(parent, kAppDocumentsFolderName))
            .create();
        await File(_join(files, 'dump.nfc')).create();
      }

      /// That nothing listed is one of [keep] that exists, holds one or is
      /// inside one.
      void expectNoneOf(List<String> listed, List<Directory> keep) {
        String c(String p) => p.replaceAll(r'\', '/').toLowerCase();
        for (final path in listed) {
          for (final dir in keep.where((d) => d.existsSync())) {
            final (p, k) = (c(path), c(dir.path));
            expect(
              p == k || p.startsWith('$k/') || k.startsWith('$p/'),
              isFalse,
              reason: '$path is, holds or is in $dir',
            );
          }
        }
      }

      test(
        'the resolver names the chosen, Documents and support folders',
        () async {
          final chosen = await Directory(_join(root, 'Chosen')).create();
          final keep = await roots(chosen: chosen);
          expect(
            keep.map((d) => d.path),
            unorderedEquals([
              _join(chosen, kAppDocumentsFolderName),
              _join(
                Directory(_join(root, 'Documents')),
                kAppDocumentsFolderName,
              ),
              _join(support, kAppDocumentsFolderName),
            ]),
          );
        },
      );

      test('the support folder chosen to hold them', () async {
        // Choosing the support folder's parent makes the support folder the
        // user's own `qUnleashed` folder - by name, on Windows.
        final named = await Directory(_join(root, kAppDocumentsFolderName))
            .create();
        support = named;
        await File(_join(support, 'dump.nfc')).create();
        final keep = await roots(chosen: root);
        final listed = await collect(keep: keep);
        expect(listed, isEmpty);
      });

      // This and the next are kept by the folder's name as well as by the
      // resolver, and either alone keeps them: they pin the outcome, not the
      // mechanism. The two after them are the resolver's alone.
      test('a folder chosen inside the support folder', () async {
        final cache = await Directory(_join(support, 'http_cache')).create();
        await filesIn(cache);
        await File(_join(support, 'shared_preferences.json')).create();
        final keep = await roots(chosen: cache);
        final listed = await collect(keep: keep);
        expect(listed, [_join(support, 'shared_preferences.json')]);
        expectNoneOf(listed, keep);
      });

      test('a folder chosen inside an app temporary folder', () async {
        final share = await Directory(_join(temp, kShareTempName)).create();
        await filesIn(share);
        final update = await Directory(_join(temp, kAppUpdateTempName))
            .create();
        final keep = await roots(chosen: share);
        final listed = await collect(keep: keep);
        expect(listed, [support.path, update.path]..sort());
        expectNoneOf(listed, keep);
      });

      test('a support folder inside the user\'s files', () async {
        final chosen = await Directory(_join(root, 'Chosen')).create();
        support = await Directory(
          _join(Directory(_join(chosen, kAppDocumentsFolderName)), 'inner'),
        ).create(recursive: true);
        await File(_join(support, 'settings.json')).create();
        final keep = await roots(chosen: chosen);
        expect(await collect(keep: keep), isEmpty);
      });

      test('a chosen folder spelled with a trailing separator', () async {
        // As a folder picker can return it, which `pathJoin` turns into a
        // doubled separator before `qUnleashed`.
        support = await Directory(_join(root, kAppDocumentsFolderName))
            .create();
        await File(_join(support, 'dump.nfc')).create();
        final keep = await roots(
          chosen: Directory('${root.path}${Platform.pathSeparator}'),
        );
        expect(await collect(keep: keep), isEmpty);
      });

      test('the uninstall window lists through the resolver', () async {
        // The list the window writes when none is injected, which a test that
        // injects one never reaches: the support folder chosen as the files
        // folder - which its name alone cannot tell - stays.
        support = await Directory(_join(root, kAppDocumentsFolderName))
            .create();
        await File(_join(support, 'dump.nfc')).create();
        final update = await Directory(_join(temp, kAppUpdateTempName))
            .create();
        await roots(chosen: root);
        useStubPathProvider(
          StubPathProvider(support: support.path, temporary: temp.path),
        );
        final work = Directory(_join(root, 'work'));
        final c = WindowsUninstallController(
          uninstaller: r'C:\u\unins000.exe',
          quit: () async {},
          workDirectory: () async => work,
          start: (_, _) async {},
          processId: 1,
        )..deleteData = true;
        await c.uninstall();
        final list = File(
          _join(work, WindowsUninstallController.deleteListName),
        ).readAsStringSync();
        expect(list.replaceFirst('\uFEFF', '').split('\r\n'), [update.path]);
      });

      test('a chosen folder never written to keeps nothing back', () async {
        // Its `qUnleashed` was never made, so there is nothing in it to keep.
        final cache = await Directory(_join(support, 'http_cache')).create();
        final keep = await roots(chosen: cache);
        expect(await collect(keep: keep), [support.path]);
      });
    });
  });

  group('WindowsUninstallController', () {
    const uninstaller = r'C:\Programs\qUnleashed\unins000.exe';
    late Directory work;
    late List<(String, List<String>)> started;
    late Object? startError;
    late int quits;
    late Future<List<String>> Function() data;

    setUp(() {
      work = Directory(
        _join(root, WindowsUninstallController.workDirectoryName),
      );
      started = [];
      startError = null;
      quits = 0;
      data = () async => [
        r'C:\Users\Анна\AppData\Roaming\com.darkflippers\qUnleashed',
      ];
      recordKeptLines();
    });

    WindowsUninstallController controller({
      String? uninstaller = uninstaller,
    }) => WindowsUninstallController(
      uninstaller: uninstaller,
      quit: () async => quits++,
      dataToDelete: () => data(),
      workDirectory: () async => work,
      processId: 4242,
      start: (executable, args) async {
        final error = startError;
        if (error != null) throw error;
        started.add((executable, args));
      },
    );

    test('with no uninstaller beside it, has nothing to do', () async {
      final c = controller(uninstaller: null);
      expect(c.step, UninstallStep.notInstalled);
      await c.uninstall();
      expect(started, isEmpty);
      expect(quits, 0);
    });

    test(
      'starts the uninstaller for the app\'s own uninstall, then ends',
      () async {
        final c = controller();
        expect(c.step, UninstallStep.confirm);
        expect(c.deleteData, isFalse);
        await c.uninstall();
        expect(started.single.$1, uninstaller);
        expect(started.single.$2, [
          '/FROMAPP=1',
          '/SILENT',
          '/SUPPRESSMSGBOXES',
          '/NORESTART',
          '/WAITPID=4242',
          '/LOG=${_join(work, WindowsUninstallController.logName)}',
        ]);
        expect(quits, 1);
        expect(
          File(_join(work, WindowsUninstallController.deleteListName))
              .existsSync(),
          isFalse,
        );
      },
    );

    test('with the data, passes the list of it, in UTF-8', () async {
      final paths = [
        ...await data(),
        r'C:\Users\Анна\AppData\Local\Temp\qunleashed_share',
      ];
      data = () async => paths;
      final c = controller();
      var notified = 0;
      c.addListener(() => notified++);
      c.deleteData = true;
      c.deleteData = true;
      expect(notified, 1);
      await c.uninstall();
      final list = _join(work, WindowsUninstallController.deleteListName);
      expect(started.single.$2.last, '/DELETEDATA=$list');
      final bytes = File(list).readAsBytesSync();
      // A byte order mark, then the lines as Inno Setup's
      // LoadStringsFromFile splits them.
      expect(bytes.take(3), [0xEF, 0xBB, 0xBF]);
      expect(utf8.decode(bytes.skip(3).toList()), paths.join('\r\n'));
      expect(quits, 1);
    });

    test(
      'an uninstaller that will not start says why, and can be tried again',
      () async {
        startError = const ProcessException(uninstaller, [], 'not found', 2);
        final c = controller();
        await c.uninstall();
        expect(c.step, UninstallStep.failed);
        expect(c.busy, isFalse);
        expect(c.error, contains('not found'));
        expect(quits, 0);
        final warned = keptAbout('[Uninstall] the uninstaller did not start');
        expect(warned.single, contains('not found'));
        expect(keptLevelOf(warned.single), KeptLevel.warning);
        expect(keptAbout('[Uninstall] the list'), isEmpty);

        startError = null;
        await c.uninstall();
        expect(started, hasLength(1));
        expect(quits, 1);
      },
    );

    test(
      'a list that cannot be made fails the uninstall, and does not drop it',
      () async {
        // Not "uninstall anyway, deleting nothing": the user asked for the
        // data to go, and would not know it had stayed.
        data = () async => throw const FileSystemException('denied');
        final c = controller()..deleteData = true;
        await c.uninstall();
        expect(c.step, UninstallStep.failed);
        expect(c.error, contains('denied'));
        expect(started, isEmpty);
        expect(quits, 0);
        // Named as what failed, not as an uninstaller that would not start.
        final warned = keptAbout(
          '[Uninstall] the list of what to delete could not be made',
        );
        expect(keptLevelOf(warned.single), KeptLevel.warning);
        expect(keptAbout('[Uninstall] the uninstaller'), isEmpty);

        c.deleteData = false;
        await c.uninstall();
        expect(
          started.single.$2.any((a) => a.startsWith('/DELETEDATA')),
          isFalse,
        );
        expect(quits, 1);
      },
    );

    test('one start at a time', () async {
      final c = controller();
      final first = c.uninstall();
      await c.uninstall();
      await first;
      expect(started, hasLength(1));
      expect(quits, 1);
    });

    test(
      'while the list is made, the answer is fixed and Cancel wins',
      () async {
        final listing = Completer<List<String>>();
        data = () => listing.future;
        final c = controller()..deleteData = true;
        var notified = 0;
        c.addListener(() => notified++);
        final pending = c.uninstall();
        expect(c.busy, isTrue);
        expect(notified, 1, reason: 'the window disables its answers');
        c.deleteData = false;
        expect(c.deleteData, isTrue);

        await c.cancel();
        listing.complete(['C:\\x']);
        await pending;
        expect(started, isEmpty);
        expect(quits, 1);
      },
    );

    test('cancel ends once, and nothing starts after it', () async {
      final c = controller();
      await c.cancel();
      await c.cancel();
      await c.uninstall();
      expect(quits, 1);
      expect(started, isEmpty);
    });

    test('reads the ready file the uninstaller names', () {
      expect(
        WindowsUninstallController.readyFileIn([
          WindowsUninstallController.uninstallSwitch,
          r'--ready=C:\Users\Анна Ш\AppData\Local\Temp\x.ready',
        ]),
        r'C:\Users\Анна Ш\AppData\Local\Temp\x.ready',
      );
      expect(
        WindowsUninstallController.readyFileIn([
          WindowsUninstallController.uninstallSwitch,
        ]),
        isNull,
      );
      expect(WindowsUninstallController.readyFileIn(['--ready=']), isNull);
    });

    test('a window that opened too late closes, and starts nothing', () async {
      // The uninstaller stopped waiting and deleted the file itself, so this
      // window would stand beside its uninstall: it closes instead, and says
      // why.
      final c = controller();
      await c.windowIsOpen(_join(root, 'gone'));
      expect(quits, 1);
      expect(
        keptAbout('[Uninstall] could not tell the uninstaller').single,
        isNotEmpty,
      );
      await c.uninstall();
      expect(started, isEmpty);
    });

    test('a window that opened in time says so by deleting the file', () async {
      final ready = await File(_join(root, 'ready')).create();
      final c = controller();
      await c.windowIsOpen(ready.path);
      expect(ready.existsSync(), isFalse);
      expect(quits, 0);
      expect(keptLines, isEmpty);
    });

    test('reads the uninstaller that started it, whatever its number', () {
      // In a folder another Inno setup used first, it is not unins000.exe.
      const unins = r'C:\Tools\Анна\unins001.exe';
      expect(
        WindowsUninstallController.uninstallerIn([
          WindowsUninstallController.uninstallSwitch,
          r'--ready=C:\t\ready',
          '--uninstaller=$unins',
        ]),
        unins,
      );
      expect(
        WindowsUninstallController.uninstallerIn([
          WindowsUninstallController.uninstallSwitch,
        ]),
        isNull,
      );
    });
  });

  group('what the packaging files must agree on', () {
    // qunleashed.iss, launcher.cs and windows.ps1 run in no PR job, so the
    // names both halves use are checked here, from the Dart side.
    final iss = File('windows/packaging/qunleashed.iss').readAsStringSync();

    test('the switches the uninstaller starts the app with', () {
      expect(
        iss,
        contains(
          '#define UninstallSwitch '
          '"${WindowsUninstallController.uninstallSwitch}"',
        ),
      );
      expect(iss, contains('#define ReadySwitch "$readySwitch"'));
      expect(
        iss,
        contains(
          '#define UninstallerSwitch '
          '"${WindowsUninstallController.uninstallerSwitch}"',
        ),
      );
      // And that it passes them, rather than only defining them - its own
      // path as Inno Setup names it, not one the app would guess.
      expect(
        iss,
        contains(
          "'{#UninstallSwitch} ' + AddQuotes('{#ReadySwitch}=' + Ready) + ' ' "
          "+ AddQuotes('{#UninstallerSwitch}=' + "
          "ExpandConstant('{uninstallexe}'))",
        ),
      );
    });

    test('the switches the app starts the uninstaller with', () {
      // FROMAPP=1 to carry it out rather than hand it back, WAITPID to wait
      // for the app, DELETEDATA for the list.
      expect(iss, contains("ExpandConstant('{param:FROMAPP|0}') = '1'"));
      expect(iss, contains('{param:WAITPID|0}'));
      expect(iss, contains('{param:DELETEDATA|}'));
    });

    test('the executable every half starts', () {
      const name = InstalledCopy.executableName;
      expect(iss, contains('#define AppExe "$name"'));
      expect(
        File('windows/packaging/launcher.cs').readAsStringSync(),
        contains('AppExe = "$name"'),
      );
      expect(
        File('windows/CMakeLists.txt').readAsStringSync(),
        contains('set(BINARY_NAME "${name.replaceAll('.exe', '')}")'),
      );
    });

    test('the temporary folders the download unpacks into', () {
      final launcher = File('windows/packaging/launcher.cs').readAsStringSync();
      expect(launcher, contains('"$kDownloadAppTempPrefix"'));
      expect(launcher, contains('"$kDownloadSetupTempPrefix"'));
      expect(launcher, contains('"$kLaunchErrorTempName"'));
    });

    test('the registry keys the notification plugin writes', () {
      const id = NotificationCenter.windowsAppUserModelId;
      const guid = NotificationCenter.windowsGuid;
      final smokeTest = File('.github/scripts/build/windows_smoke_test.ps1')
          .readAsStringSync();
      for (final key in [
        'Software\\Classes\\AppUserModelId\\$id',
        'Software\\Classes\\CLSID\\{$guid}',
        'Software\\Microsoft\\Windows\\CurrentVersion\\PushNotifications'
            '\\Backup\\$id',
      ]) {
        expect(
          iss,
          contains(
            'Root: HKCU; Subkey: "${key.replaceAll('{', '{{')}"; '
            'Flags: dontcreatekey uninsdeletekey',
          ),
        );
        expect(smokeTest, contains('"HKCU:\\$key"'));
      }
    });

    test('the plugin is still the line those keys were read from', () {
      final entry = RegExp(
        r'\n  flutter_local_notifications_windows:\n(?:    .*\n)*?'
        r'    version: "([^"]+)"',
      ).firstMatch(File('pubspec.lock').readAsStringSync());
      expect(
        entry?.group(1),
        startsWith('4.1.'),
        reason:
            'flutter_local_notifications_windows moved off 4.1: see that '
            'UpdateRegistry in its src/plugin.cpp writes no other key, as '
            '4.1.0 did, then update this',
      );
    });

    test('what only a build needs stays out of both', () {
      final build = File('.github/scripts/build/windows.ps1')
          .readAsStringSync();
      final excluded = RegExp(r'\$BuildOnly = @\(([^)]*)\)')
          .firstMatch(build)!
          .group(1)!
          .replaceAll(RegExp(r'[" ]'), '');
      expect(iss, contains('Excludes: "$excluded"'));
    });
  });
}
