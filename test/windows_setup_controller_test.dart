import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/app_update/app_version.dart';
import 'package:qunleashed/services/app_update/windows_installer.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:qunleashed/services/windows_setup/controller.dart';
import 'package:qunleashed/services/windows_setup/installed_copy.dart';
import 'package:qunleashed/services/windows_setup/switches.dart';

import 'held_file.dart';
import 'kept_lines.dart';

InstalledCopy _copy(String? version) => InstalledCopy(
  directory: r'C:\Users\u\AppData\Local\Programs\qUnleashed',
  version: version == null ? null : AppVersion.tryParse(version),
);

/// The file [copy] cannot start without.
File _snapshotOf(InstalledCopy copy) => File(
  [copy.directory, ...InstalledCopy.snapshotPath].join(Platform.pathSeparator),
);

void main() {
  group('offerFor', () {
    final current = AppVersion.tryParse('0.19.0-dev.120')!;

    test('nothing installed is offered the install', () {
      expect(offerFor(installed: null, current: current), SetupOffer.install);
    });

    test('an older copy is offered the update', () {
      expect(
        offerFor(installed: _copy('0.19.0-dev.110'), current: current),
        SetupOffer.update,
      );
    });

    test('the same version or a newer one is offered Open and Reinstall', () {
      // Never opened without asking: the download is the installer, and
      // whoever starts it is choosing.
      for (final version in ['0.19.0-dev.120', '0.19.0-dev.121', '0.19.0']) {
        expect(
          offerFor(installed: _copy(version), current: current),
          SetupOffer.reinstall,
          reason: version,
        );
      }
    });

    test('a version it cannot compare is offered the update', () {
      // An update over the same version reinstalls it, and loses nothing;
      // Open, for a copy that may be older, would leave it out of date
      // without a word.
      expect(
        offerFor(installed: _copy(null), current: current),
        SetupOffer.update,
      );
      expect(
        offerFor(installed: _copy('0.19.0'), current: null),
        SetupOffer.update,
      );
    });
  });

  test('the download never starts the installed copy without asking', () {
    // main.dart's _openSetupWindow runs in no test - it reads the registry
    // and opens a window - and it used to start a copy of this version or
    // newer and end, which left the download no way to install over it. A
    // weak test, and stronger than the nothing it replaces.
    final main = File('lib/main.dart').readAsStringSync();
    final from = main.indexOf('Future<bool> _openSetupWindow(');
    final to = main.indexOf('Future<void> _openUpdateWindow(');
    expect(from, isNot(-1));
    expect(to, greaterThan(from));
    final body = main.substring(from, to);
    expect(body, isNot(contains('.start(')));
    expect(body, isNot(contains(RegExp(r'\bexit\('))));
    // It checks that copy instead, so the window opens on the repair when
    // a file that copy needs is missing.
    expect(body, contains('controller.checkInstalled()'));
  });

  group('what the packaging files must agree on', () {
    // qunleashed.iss and launcher.cs run in no test and no PR job, so the
    // names both halves use are checked here, from the Dart side.
    test('the uninstall entry is the one the setup writes', () {
      final iss = File('windows/packaging/qunleashed.iss').readAsStringSync();
      // `{{` is Inno Setup's escape for a literal brace.
      final appId = RegExp(
        r'^AppId=\{(\{[0-9A-F-]+\})$',
        multiLine: true,
      ).firstMatch(iss)!.group(1)!;
      expect(InstalledCopy.uninstallKey, endsWith('\\${appId}_is1'));
    });

    test('the snapshot an installed copy cannot start without', () {
      expect(
        File('windows/packaging/qunleashed.iss').readAsStringSync(),
        contains(
          '#define AotSnapshot "${InstalledCopy.snapshotPath.join(r'\')}"',
        ),
      );
    });

    test('a copy without its snapshot is not whole', () async {
      // It would start, and exit again with no window, after the download
      // had handed over to it and gone.
      final dir = await Directory.systemTemp.createTemp('qu_whole_test_');
      addTearDown(() => dir.delete(recursive: true));
      final copy = InstalledCopy(directory: dir.path, version: null);
      expect(await copy.whyNotWhole(), contains('app.so'));
      await _snapshotOf(copy).create(recursive: true);
      expect(await copy.whyNotWhole(), isNull);
    });

    test("the app's own update is what has the download open it", () {
      // The download runs the setup with no window for any argument starting
      // with `/`, and an update request has to reach the app instead.
      final launcher = File('windows/packaging/launcher.cs').readAsStringSync();
      expect(
        launcher,
        contains(
          'private const string UpdateSwitch = '
          '"${AppUpdateRequest.updateSwitch}";',
        ),
      );
      // And where it tells the app that no window is coming.
      expect(
        launcher,
        contains('private const string ReadySwitch = "$readySwitch";'),
      );
    });

    test('the setup is where the download unpacks it', () {
      final launcher = File('windows/packaging/launcher.cs').readAsStringSync();
      expect(
        launcher,
        contains(
          'private const string SetupExe = '
          '"${WindowsSetupController.setupFileName}";',
        ),
      );
      final build = File('.github/scripts/build/windows.ps1')
          .readAsStringSync();
      expect(
        WindowsSetupController.setupFileName,
        '${RegExp(r'\$SetupName = "(\w+)"').firstMatch(build)!.group(1)}.exe',
      );
    });
  });

  group('WindowsSetupController', () {
    late Directory dir;
    late String exe;
    late List<(String, List<String>)> ran;
    late List<String> started;
    late int quits;
    late int justRuns;
    late int exitCode;
    late InstalledCopy? afterInstall;
    late Object? runError;
    late Object? readError;
    late Object? startError;
    late Object? justRunError;
    late Completer<void>? holdStart;
    late Completer<void>? holdRun;
    late String? logWritten;
    // How many lines were kept when each quit came: what went out first.
    late List<int> keptAtQuit;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('qu_setup_test_');
      exe = '${dir.path}${Platform.pathSeparator}qunleashed.exe';
      ran = [];
      started = [];
      quits = 0;
      justRuns = 0;
      exitCode = 0;
      afterInstall = InstalledCopy(
        directory: '${dir.path}${Platform.pathSeparator}installed',
        version: AppVersion.tryParse('0.19.0-dev.120'),
      );
      // Whole, since Open checks for the snapshot before it starts the copy.
      await _snapshotOf(afterInstall!).create(recursive: true);
      runError = null;
      readError = null;
      startError = null;
      justRunError = null;
      holdStart = null;
      holdRun = null;
      logWritten = null;
      keptAtQuit = [];
      recordKeptLines();
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    String inDir(String name) => '${dir.path}${Platform.pathSeparator}$name';

    WindowsSetupController controller({
      InstalledCopy? installed,
      AppUpdateRequest? update,
    }) => WindowsSetupController(
      executablePath: exe,
      installed: installed,
      version: AppVersion.tryParse('0.19.0-dev.120'),
      update: update,
      onJustRun: () async {
        justRuns++;
        final error = justRunError;
        if (error != null) throw error;
      },
      quit: () async {
        quits++;
        keptAtQuit.add(keptLines.length);
      },
      readInstalled: () async {
        final error = readError;
        if (error != null) throw error;
        return afterInstall;
      },
      run: (executable, args) async {
        ran.add((executable, args));
        await holdRun?.future;
        final error = runError;
        if (error != null) throw error;
        final log = logWritten;
        if (log != null) {
          await File(inDir(WindowsSetupController.logName)).writeAsString(log);
        }
        return exitCode;
      },
      start: (executable, args) async {
        await holdStart?.future;
        final error = startError;
        if (error != null) throw error;
        started.add(executable);
      },
    );

    group('offersSetup', () {
      test('only beside the setup the download unpacks', () async {
        expect(await WindowsSetupController.offersSetup(exe), isFalse);
        await File(inDir(WindowsSetupController.setupFileName)).create();
        expect(await WindowsSetupController.offersSetup(exe), isTrue);
      });

      test('and again after "Just run" was chosen for that download', () async {
        // Remembered, it left that download no way to install (#581).
        await File(inDir(WindowsSetupController.setupFileName)).create();
        await controller().justRun();
        expect(justRuns, 1);
        expect(await WindowsSetupController.offersSetup(exe), isTrue);
      });

      test('and never for an installed copy, setup or not', () async {
        // Which would find itself installed at its own version, and offer
        // to open itself on every start.
        await File(inDir(WindowsSetupController.setupFileName)).create();
        await File(inDir(WindowsInstaller.markerName)).create();
        expect(await WindowsSetupController.offersSetup(exe), isFalse);
      });
    });

    test('install runs the setup beside it silently, then is ready', () async {
      final c = controller();
      expect(c.isUpdate, isFalse);
      final steps = <SetupStep>[];
      c.addListener(() => steps.add(c.step));
      await c.install();
      expect(ran.single.$1, inDir(WindowsSetupController.setupFileName));
      expect(ran.single.$2, [
        '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/CLOSEAPPLICATIONS',
        '/LOG=${inDir(WindowsSetupController.logName)}',
      ]);
      expect(steps, [SetupStep.installing, SetupStep.ready]);
      expect(c.installed, same(afterInstall));
      expect(keptLines, isEmpty);
    });

    test('a setup that fails says how, with the end of its log', () async {
      exitCode = 5;
      logWritten = 'line one\nAborted: no space left';
      final c = controller();
      await c.install();
      expect(c.step, SetupStep.failed);
      expect(c.exitCode, 5);
      expect(c.logTail, 'line one\nAborted: no space left');
      expect(c.error, isNull);
      final warned = keptAbout('[Setup] installing failed');
      expect(warned.single, contains('exited with 5'));
      expect(warned.single, contains('Aborted: no space left'));
      expect(keptLevelOf(warned.single), KeptLevel.warning);
    });

    test('an entry that cannot be read after the setup says so', () async {
      readError = const FileSystemException('registry unreadable');
      final c = controller();
      await c.install();
      expect(c.step, SetupStep.failed);
      expect(c.exitCode, isNull);
      // The window shows this rather than a log that ends in success.
      expect(c.error, contains('registry unreadable'));
      final warned = keptAbout('[Setup] installing failed').single;
      expect(warned, contains('its uninstall entry could not be read'));
      expect(warned, contains('registry unreadable'));
      expect(warned, isNot(contains('did not run')));
    });

    test('a setup that leaves no copy behind has failed', () async {
      afterInstall = null;
      final c = controller();
      await c.install();
      expect(c.step, SetupStep.failed);
      expect(c.exitCode, isNull);
      expect(c.error, isNull);
      expect(c.logTail, 'no ${WindowsSetupController.logName}');
    });

    test(
      'a setup that cannot start has failed, and can be tried again',
      () async {
        runError = const ProcessException('setup.exe', [], 'blocked', 5);
        final c = controller();
        await c.install();
        expect(c.step, SetupStep.failed);
        // Its reason, not a setup log left by some earlier run.
        expect(c.error, contains('blocked'));
        expect(keptAbout('did not run').single, contains('blocked'));

        runError = null;
        await c.install();
        expect(c.step, SetupStep.ready);
        expect(c.exitCode, isNull);
        expect(c.logTail, isNull);
        expect(c.error, isNull);
      },
    );

    test('one install at a time', () async {
      final c = controller();
      final first = c.install();
      await c.install();
      await first;
      expect(ran, hasLength(1));
    });

    test('an older copy makes it an update', () {
      final old = _copy('0.19.0-dev.100');
      final c = controller(installed: old);
      expect(c.offer, SetupOffer.update);
      expect(c.isUpdate, isTrue);
      expect(c.offersOpen, isFalse);
      expect(c.installed, same(old));
    });

    group('with this version or a newer one installed', () {
      test('it asks, offering Open and Reinstall', () {
        final c = controller(installed: afterInstall);
        expect(c.step, SetupStep.choose);
        expect(c.offer, SetupOffer.reinstall);
        expect(c.offersOpen, isTrue);
        // Installing, not Updating: a reinstall puts the same version back,
        // or an older one over a newer.
        expect(c.isUpdate, isFalse);
        expect(c.newerInstalled, isFalse);
        expect(controller(installed: _copy('0.19.0')).newerInstalled, isTrue);
        expect(
          controller(installed: _copy('0.19.0-dev.100')).newerInstalled,
          isFalse,
        );
      });

      test(
        'after Reinstall, an Open that fails is the Ready step\'s',
        () async {
          // Not the choice's: what is installed now is what this window made.
          final c = controller(installed: afterInstall);
          await c.install();
          expect(c.offersOpen, isFalse);
          startError = const ProcessException('qunleashed.exe', [], 'gone', 2);
          await c.openInstalled();
          expect(c.step, SetupStep.ready);
          expect(c.error, contains('gone'));
          expect(c.installedWillNotStart, isNull);
        },
      );

      test(
        'after Reinstall, a copy missing its snapshot failed the setup',
        () async {
          final c = controller(installed: afterInstall);
          await c.install();
          await _snapshotOf(afterInstall!).delete();
          await c.openInstalled();
          expect(c.step, SetupStep.failed);
          expect(c.missingFile, contains('app.so'));
          expect(c.installedWillNotStart, isNull);
        },
      );

      test('Open starts that copy, then ends', () async {
        final c = controller(installed: afterInstall);
        await c.openInstalled();
        expect(started, [afterInstall!.executable]);
        expect(ran, isEmpty);
        expect(quits, 1);
      });

      test('Reinstall runs the setup, then is ready', () async {
        final c = controller(installed: afterInstall);
        await c.install();
        expect(ran, hasLength(1));
        expect(c.step, SetupStep.ready);
        expect(started, isEmpty);
      });

      test(
        'a copy Windows will not start turns the choice into a repair',
        () async {
          startError = const ProcessException('qunleashed.exe', [], 'gone', 2);
          final c = controller(installed: afterInstall);
          await c.openInstalled();
          expect(quits, 0);
          expect(c.step, SetupStep.choose);
          expect(c.offer, SetupOffer.repair);
          expect(c.installedWillNotStart, contains('gone'));
          expect(c.error, isNull);
          expect(c.offersOpen, isFalse);
          expect(keptAbout('[Setup] starting').single, contains('gone'));

          // No second Open: the repair offers Reinstall, which works.
          startError = null;
          await c.openInstalled();
          expect(started, isEmpty);
          await c.install();
          expect(ran, hasLength(1));
          expect(c.step, SetupStep.ready);
        },
      );

      test('a copy that lost its snapshot turns it into a repair', () async {
        // Gone after checkInstalled looked, found when Open checks again.
        final c = controller(installed: afterInstall);
        await c.checkInstalled();
        await _snapshotOf(afterInstall!).delete();
        await c.openInstalled();
        expect(started, isEmpty);
        expect(c.step, SetupStep.choose);
        expect(c.offer, SetupOffer.repair);
        expect(c.installedWillNotStart, contains('app.so'));
        // Not the failed step's line, which is for a copy this window made.
        expect(c.missingFile, isNull);
      });

      test(
        'one found not whole before the window shows offers no Open',
        () async {
          await _snapshotOf(afterInstall!).delete();
          final c = controller(installed: afterInstall);
          await c.checkInstalled();
          expect(c.offer, SetupOffer.repair);
          expect(c.offersOpen, isFalse);
          expect(c.installedWillNotStart, contains('app.so'));
          expect(
            keptAbout('[Setup] the installed copy will not start').single,
            contains('app.so'),
          );
        },
      );

      test('a whole copy is left as it is', () async {
        final c = controller(installed: afterInstall);
        await c.checkInstalled();
        expect(c.offersOpen, isTrue);
        expect(keptLines, isEmpty);
      });

      test(
        'an older copy is not checked: its update writes every file',
        () async {
          // No snapshot where _copy points, so a check would find one missing.
          final c = controller(installed: _copy('0.19.0-dev.100'));
          await c.checkInstalled();
          expect(c.offer, SetupOffer.update);
          expect(c.installedWillNotStart, isNull);
        },
      );
    });

    test('open starts the installed copy, then ends', () async {
      final c = controller();
      await c.install();
      await c.openInstalled();
      expect(started, [afterInstall!.executable]);
      expect(quits, 1);
    });

    test('a copy that will not start leaves the window working', () async {
      startError = const ProcessException('qunleashed.exe', [], 'gone', 2);
      final c = controller();
      await c.install();
      await c.openInstalled();
      expect(quits, 0);
      // Said in the window, not only in the log.
      expect(c.step, SetupStep.ready);
      expect(c.error, contains('gone'));
      expect(keptAbout('[Setup] starting').single, contains('gone'));

      // Open again, once whatever stood in the way is gone.
      startError = null;
      await c.openInstalled();
      expect(started, [afterInstall!.executable]);
      expect(quits, 1);
      expect(c.step, SetupStep.ready);
    });

    test('a copy that lost its snapshot fails, for Retry', () async {
      // Whatever takes a snapshot away - as before a reinstall - can do so
      // after this setup too, and the copy would exit with no window after
      // this one had gone. Open, or the Start menu, would find the same.
      final c = controller();
      await c.install();
      await _snapshotOf(afterInstall!).delete();
      await c.openInstalled();
      expect(started, isEmpty);
      expect(quits, 0);
      expect(c.step, SetupStep.failed);
      expect(c.missingFile, contains('app.so'));
      expect(c.error, isNull);
      expect(
        keptAbout('[Setup] the installed copy is not whole').single,
        contains('app.so'),
      );

      // Retry: the setup puts it back - here, the test does - and Open then
      // starts the copy.
      await _snapshotOf(afterInstall!).create(recursive: true);
      await c.install();
      expect(c.missingFile, isNull);
      await c.openInstalled();
      expect(started, [afterInstall!.executable]);
      expect(quits, 1);
    });

    test('closed while the setup runs, it closes once that reported', () async {
      // The window has no button then, but the title bar has its own.
      exitCode = 5;
      holdRun = Completer<void>();
      final c = controller();
      final installing = c.install();
      expect(c.step, SetupStep.installing);
      await c.cancel();
      expect(c.closesWhenInstalled, isTrue);
      expect(quits, 0);

      holdRun!.complete();
      await installing;
      expect(keptAbout('[Setup] installing failed'), hasLength(1));
      // After the report, which closing first would lose.
      expect(keptAtQuit, [1]);
    });

    test(
      'closed while a setup that succeeds runs, it closes on Ready',
      () async {
        holdRun = Completer<void>();
        final c = controller();
        final installing = c.install();
        await c.cancel();
        expect(quits, 0);
        holdRun!.complete();
        await installing;
        expect(c.step, SetupStep.ready);
        expect(started, isEmpty);
        expect(quits, 1);
      },
    );

    test('closed twice while the setup runs, it closes at once', () async {
      // A setup that never ends must not hold the window with it.
      holdRun = Completer<void>();
      final c = controller();
      final installing = c.install();
      await c.cancel();
      // Where a hung setup stands, as its log says.
      await File(inDir(WindowsSetupController.logName))
          .writeAsString('Closing applications: qunleashed.exe');
      await c.cancel();
      expect(quits, 1);
      final warned = keptAbout(
        '[Setup] closed while the setup was still running',
      );
      // With where the setup had got to, a field for how long (0 s here: the
      // clock itself is not pinned), and before the window went, which would
      // take the report with it.
      expect(warned.single, contains('Closing applications: qunleashed.exe'));
      expect(warned.single, contains(' s in;'));
      expect(keptAtQuit, [1]);

      holdRun!.complete();
      await installing;
      expect(quits, 1);
    });

    test('a setup that ends while the second close reads its log', () async {
      // The close reads the log before it goes, and the setup may finish in
      // between: one close, not one from each.
      holdRun = Completer<void>();
      final c = controller();
      final installing = c.install();
      await c.cancel();
      final second = c.cancel();
      holdRun!.complete();
      await installing;
      // The setup did finish first - fakes are microtasks, the log read is
      // real I/O - or this would prove nothing about the order.
      expect(
        keptAbout('[Setup] closed while the setup was still running'),
        isEmpty,
      );
      await second;
      expect(quits, 1);
    });

    test('open twice starts one copy', () async {
      final c = controller();
      await c.install();
      holdStart = Completer<void>();
      final first = c.openInstalled();
      await c.openInstalled();
      await c.cancel();
      holdStart!.complete();
      await first;
      expect(started, hasLength(1));
      expect(quits, 1);
    });

    test('each button works only where its step offers it', () async {
      final c = controller(installed: _copy('0.19.0-dev.100'));
      // Open is for the copy the setup made, not the older one found first.
      // That copy has no snapshot, so an Open let through would fail rather
      // than start it: through the choice it would leave the repair, through
      // the step check the failed step and missingFile.
      await c.openInstalled();
      expect(started, isEmpty);
      expect(c.step, SetupStep.choose);
      expect(c.missingFile, isNull);
      expect(c.offer, SetupOffer.update);
      expect(c.installedWillNotStart, isNull);

      await c.install();
      expect(c.step, SetupStep.ready);
      await c.install();
      await c.justRun();
      expect(ran, hasLength(1));
      expect(justRuns, 0);
    });

    test('a hand-over that fails gives the buttons back', () async {
      justRunError = StateError('no window');
      final c = controller();
      await expectLater(c.justRun(), throwsStateError);
      await c.cancel();
      expect(quits, 1);
    });

    test('cancel ends once, and nothing runs after it', () async {
      final c = controller();
      await c.cancel();
      await c.cancel();
      await c.install();
      await c.justRun();
      expect(quits, 1);
      expect(ran, isEmpty);
      expect(justRuns, 0);
    });

    group("the app's own update", () {
      late File ready;
      late AppUpdateRequest request;

      setUp(() async {
        ready = File(inDir('update-window.ready'));
        await ready.create();
        request = AppUpdateRequest(
          appPid: 4242,
          log: inDir('update.log'),
          ready: ready.path,
        );
      });

      // Until the setup has been run: the ready file goes first, which is
      // real I/O the fakes do not wait on.
      Future<void> untilRun(int count) async {
        for (var i = 0; i < 500 && ran.length < count; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(ran, hasLength(count));
      }

      test('opens at Updating, as an update', () {
        final c = controller(update: request);
        expect(c.step, SetupStep.installing);
        expect(c.isUpdate, isTrue);
      });

      test(
        'tells the app it is up, runs the setup as asked, then closes',
        () async {
          holdRun = Completer<void>();
          final c = controller(update: request);
          final updating = c.startUpdate();
          await untilRun(1);
          // Gone before the setup runs: the app closes for it only then.
          expect(await ready.exists(), isFalse);
          expect(ran.single.$1, inDir(WindowsSetupController.setupFileName));
          expect(ran.single.$2, request.setupSwitches);
          expect(quits, 0);

          holdRun!.complete();
          await updating;
          // Still Updating as it goes: the setup has started the app again.
          expect(c.step, SetupStep.installing);
          expect(quits, 1);
          expect(keptLines, isEmpty);
        },
      );

      test('a setup that fails is shown, as for a double-click', () async {
        // It may have started nothing again - not when it failed before its
        // own code ran - and this window is then all the user has.
        exitCode = 5;
        await File(request.log).writeAsString('Aborted: no space left');
        final c = controller(update: request);
        await c.startUpdate();
        expect(c.step, SetupStep.failed);
        expect(c.exitCode, 5);
        expect(c.logTail, 'Aborted: no space left');
        expect(keptAbout('[Setup] installing failed'), hasLength(1));
        expect(quits, 0);
        // Not for an update: its copy goes when this window closes.
        await c.justRun();
        expect(justRuns, 0);
      });

      test('a setup that does not run is shown, and Retry updates', () async {
        runError = const ProcessException('setup.exe', [], 'blocked', 5);
        await File(request.log).writeAsString('the log the app named');
        final c = controller(update: request);
        await c.startUpdate();
        expect(c.step, SetupStep.failed);
        expect(c.error, contains('blocked'));
        // The log the app reads back, not one beside the setup.
        expect(c.logTail, 'the log the app named');
        expect(keptAbout('[Setup] installing failed'), hasLength(1));
        expect(quits, 0);

        runError = null;
        await c.install();
        expect(ran, hasLength(2));
        expect(ran.last.$2, request.setupSwitches);
        expect(quits, 1);
      });

      test('runs once', () async {
        final c = controller(update: request);
        await Future.wait([c.startUpdate(), c.startUpdate()]);
        expect(ran, hasLength(1));
        expect(quits, 1);
        // A second one would find the file gone, and say it came too late.
        expect(keptLines, isEmpty);
      });

      test('too late for the app, it closes without installing', () async {
        // The app gave up waiting, took the file back, and says the update
        // failed: a setup run now would replace the copy under it.
        await ready.delete();
        final c = controller(update: request);
        await c.startUpdate();
        expect(ran, isEmpty);
        expect(quits, 1);
        final line = keptAbout('could not take the update').single;
        expect(keptLevelOf(line), KeptLevel.caught);
      });

      test('a ready file held for a moment is taken all the same', () async {
        // As a scanner reading a file this fresh can hold it.
        final letGo = await holdFromDeleting(ready);
        addTearDown(letGo);
        final released = Future<void>.delayed(
          const Duration(milliseconds: 300),
          letGo,
        );
        final c = controller(update: request);
        await c.startUpdate();
        await released;
        expect(await ready.exists(), isFalse);
        expect(ran, hasLength(1));
        expect(quits, 1);
        expect(keptLines, isEmpty);
      });

      test('held past its tries, it closes without installing', () async {
        // The app may yet take it, and stays open saying the update failed:
        // a setup run now would replace the copy under it.
        addTearDown(await holdFromDeleting(ready));
        final c = controller(update: request);
        await c.startUpdate();
        expect(ran, isEmpty);
        expect(quits, 1);
        expect(keptAbout('could not take the update'), hasLength(1));
      });

      test(
        'closed once while it runs, it waits for the setup, then closes once',
        () async {
          // The setup closes the window anyway once it went through: what
          // this holds is that the press does not close it mid-setup, and
          // that the two do not close it twice.
          holdRun = Completer<void>();
          final c = controller(update: request);
          final updating = c.startUpdate();
          await untilRun(1);
          await c.cancel();
          expect(c.closesWhenInstalled, isTrue);
          expect(quits, 0);
          holdRun!.complete();
          await updating;
          expect(quits, 1);
        },
      );

      test(
        'closed twice while it runs, it closes then and only then',
        () async {
          holdRun = Completer<void>();
          final c = controller(update: request);
          final updating = c.startUpdate();
          await untilRun(1);
          await c.cancel();
          await c.cancel();
          expect(quits, 1);
          holdRun!.complete();
          await updating;
          expect(quits, 1);
        },
      );

      for (final (name, failure) in [
        (
          'did not run',
          () => runError = const ProcessException('setup.exe', [], 'no', 5),
        ),
        ('exited with a failure', () => exitCode = 5),
      ]) {
        test(
          'closed once meanwhile, a setup that $name stays on screen',
          () async {
            // The app has closed for the update, and a setup that did not run
            // starts nothing again: closing would leave nothing on screen.
            failure();
            holdRun = Completer<void>();
            final c = controller(update: request);
            final updating = c.startUpdate();
            await untilRun(1);
            await c.cancel();
            expect(c.closesWhenInstalled, isTrue);
            holdRun!.complete();
            await updating;
            expect(c.step, SetupStep.failed);
            expect(quits, 0);
            // Close is the user's own again.
            await c.cancel();
            expect(quits, 1);
          },
        );

        test('closed once meanwhile, a setup that $name is retried with the '
            'close forgotten', () async {
          // Otherwise Retry would say the window closes when done, and one
          // press would close it in the middle of the setup.
          failure();
          holdRun = Completer<void>();
          final c = controller(update: request);
          final updating = c.startUpdate();
          await untilRun(1);
          await c.cancel();
          holdRun!.complete();
          await updating;
          expect(c.step, SetupStep.failed);
          runError = null;
          exitCode = 0;
          holdRun = Completer<void>();
          final retrying = c.install();
          await untilRun(2);
          expect(c.step, SetupStep.installing);
          expect(c.closesWhenInstalled, isFalse);
          await c.cancel();
          expect(quits, 0);
          holdRun!.complete();
          await retrying;
          expect(quits, 1);
        });
      }

      test('without one, there is nothing to start', () async {
        final c = controller();
        await c.startUpdate();
        expect(ran, isEmpty);
        expect(c.step, SetupStep.choose);
      });
    });
  });
}
