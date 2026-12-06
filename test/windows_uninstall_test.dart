// The app's half of a Windows uninstall: what "also delete settings and
// cache" lists, how the uninstaller is started, and that the packaging files
// agree with both.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/app_update/app_version.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/storage/documents_root.dart'
    show kAppDocumentsFolderName;
import 'package:qunleashed/services/storage/paths.dart';
import 'package:qunleashed/services/windows_setup/installed_copy.dart';
import 'package:qunleashed/services/windows_setup/uninstall.dart';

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

    Future<List<String>> collect() async =>
        (await appDataToDelete(support: support, temp: temp))..sort();

    test('the support folder whole, when it holds no user files', () async {
      await File(_join(support, 'shared_preferences.json')).create();
      await Directory(_join(support, 'http_cache')).create();
      expect(await collect(), [support.path]);
    });

    test('around the user files the fallback put in it', () async {
      // Where the files go when Documents will not open, and where they stay.
      // Matched without case: Windows paths do not have one.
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

    test('nothing, when neither folder is there', () async {
      await support.delete();
      await temp.delete();
      expect(await collect(), isEmpty);
    });
  });

  group('InstalledCopy.uninstallerOf', () {
    test('reads the path out of the command', () {
      const exe =
          r'C:\Users\Анна Ш\AppData\Local\Programs\qUnleashed\unins000.exe';
      expect(InstalledCopy.uninstallerOf('"$exe"'), exe);
      expect(InstalledCopy.uninstallerOf(' "$exe" /SILENT '), exe);
      expect(InstalledCopy.uninstallerOf(exe), exe);
    });

    test('is null for none', () {
      expect(InstalledCopy.uninstallerOf(null), isNull);
      expect(InstalledCopy.uninstallerOf('  '), isNull);
      expect(InstalledCopy.uninstallerOf('""'), isNull);
    });
  });

  group('WindowsUninstallController', () {
    const uninstaller = r'C:\Programs\qUnleashed\unins000.exe';
    final copy = InstalledCopy(
      directory: r'C:\Programs\qUnleashed',
      version: AppVersion.tryParse('0.19.0-dev.100'),
      uninstaller: uninstaller,
    );
    late Directory work;
    late List<(String, List<String>)> started;
    late Object? startError;
    late int quits;
    late List<String> data;

    setUp(() {
      work = Directory(
        _join(root, WindowsUninstallController.workDirectoryName),
      );
      started = [];
      startError = null;
      quits = 0;
      data = [r'C:\Users\Анна\AppData\Roaming\com.darkflippers\qUnleashed'];
      recordKeptLines();
    });

    WindowsUninstallController controller({InstalledCopy? installed}) =>
        WindowsUninstallController(
          installed: installed,
          quit: () async => quits++,
          dataToDelete: () async => data,
          workDirectory: () async => work,
          processId: 4242,
          start: (executable, args) async {
            final error = startError;
            if (error != null) throw error;
            started.add((executable, args));
          },
        );

    test(
      'with no copy, or none naming its uninstaller, has nothing to do',
      () async {
        for (final installed in [
          null,
          InstalledCopy(directory: copy.directory, version: copy.version),
        ]) {
          final c = controller(installed: installed);
          expect(c.step, UninstallStep.notInstalled);
          await c.uninstall();
          expect(started, isEmpty);
          expect(quits, 0);
        }
      },
    );

    test(
      'starts the uninstaller for the app\'s own uninstall, then ends',
      () async {
        final c = controller(installed: copy);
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
      data = [...data, r'C:\Users\Анна\AppData\Local\Temp\qunleashed_share'];
      final c = controller(installed: copy);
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
      expect(utf8.decode(bytes.skip(3).toList()), data.join('\r\n'));
      expect(quits, 1);
    });

    test(
      'an uninstaller that will not start says why, and can be tried again',
      () async {
        startError = const ProcessException(uninstaller, [], 'not found', 2);
        final c = controller(installed: copy);
        await c.uninstall();
        expect(c.step, UninstallStep.failed);
        expect(c.error, contains('not found'));
        expect(quits, 0);
        final warned = keptAbout('[Uninstall] the uninstaller did not start');
        expect(warned.single, contains('not found'));
        expect(keptLevelOf(warned.single), KeptLevel.warning);

        startError = null;
        await c.uninstall();
        expect(started, hasLength(1));
        expect(quits, 1);
      },
    );

    test('one start at a time', () async {
      final c = controller(installed: copy);
      final first = c.uninstall();
      await c.uninstall();
      await first;
      expect(started, hasLength(1));
      expect(quits, 1);
    });

    test('cancel ends once, and nothing starts after it', () async {
      final c = controller(installed: copy);
      await c.cancel();
      await c.cancel();
      await c.uninstall();
      expect(quits, 1);
      expect(started, isEmpty);
    });
  });

  group('what the packaging files must agree on', () {
    // qunleashed.iss, launcher.cs and windows.ps1 run in no test and no PR
    // job, so the names both halves use are checked here, from the Dart side.
    final iss = File('windows/packaging/qunleashed.iss').readAsStringSync();

    test('the switch the uninstaller starts the app with', () {
      expect(
        iss,
        contains(
          '#define UninstallSwitch '
          '"${WindowsUninstallController.uninstallSwitch}"',
        ),
      );
    });

    test('the switches the app starts the uninstaller with', () {
      // FROMAPP to carry it out rather than hand it back, WAITPID to wait for
      // the app, DELETEDATA for the list.
      for (final param in [
        '{param:FROMAPP|0}',
        '{param:WAITPID|0}',
        '{param:DELETEDATA|}',
      ]) {
        expect(iss, contains(param));
      }
    });

    test('the temporary folders the download unpacks into', () {
      final launcher = File('windows/packaging/launcher.cs').readAsStringSync();
      expect(launcher, contains('"$kDownloadAppTempPrefix"'));
      expect(launcher, contains('"$kDownloadSetupTempPrefix"'));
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
