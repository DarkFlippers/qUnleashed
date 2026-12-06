import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/app_update/app_version.dart';
import 'package:qunleashed/services/app_update/release_feed.dart';
import 'package:qunleashed/services/app_update/windows_installer.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/windows_setup/switches.dart';

import 'held_file.dart';
import 'kept_lines.dart';

final _payload = utf8.encode('pretend this is an installer');
final _payloadSha = sha256.convert(_payload).toString();

ReleaseCandidate _release({String? sha}) => ReleaseCandidate(
  track: ReleaseTrack.stable,
  download: ReleaseAsset.tryParse(
    'qunleashed_0.18.3_windows_x64.exe',
    sha ?? _payloadSha,
  )!,
);

void main() {
  late Directory root;
  late Directory work;
  late List<String> events;
  late List<String> startedArgs;
  late String? startedExe;
  late Uri? downloaded;

  setUp(() async {
    recordKeptLines();
    root = await Directory.systemTemp.createTemp('qu_update_test_');
    work = Directory('${root.path}${Platform.pathSeparator}work');
    events = [];
    startedArgs = [];
    startedExe = null;
    downloaded = null;
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  WindowsInstaller installer({
    List<int>? bytes,
    Object? downloadError,
    Object? startError,
    Object? quitError,
    String? exe,
    Future<void> Function()? atStart,
    // The download's window: deletes the ready file this long after the
    // start, or never when null.
    Duration? windowOpensAfter = Duration.zero,
    // The download saying there is no window: written into the ready file
    // this long after the start.
    (Duration, String)? downloadSays,
    Duration windowWait = const Duration(seconds: 5),
    String attempt = '7',
  }) => WindowsInstaller(
    executablePath:
        exe ?? '${root.path}${Platform.pathSeparator}qunleashed.exe',
    workDirectory: () async => work,
    processId: 4242,
    windowWait: windowWait,
    newAttempt: () => attempt,
    download: (uri, path, {onProgress}) async {
      events.add('download');
      downloaded = uri;
      if (downloadError != null) throw downloadError;
      await File(path).writeAsBytes(bytes ?? _payload);
    },
    startDetached: (exe, args) async {
      events.add('start');
      await atStart?.call();
      if (startError != null) throw startError;
      startedExe = exe;
      startedArgs = args;
      final ready = File(AppUpdateRequest.tryParse(args)!.ready);
      if (windowOpensAfter case final after?) {
        Timer(after, () {
          events.add('window');
          ready.deleteSync();
        });
      }
      if (downloadSays case (final after, final why)) {
        Timer(after, () => ready.writeAsStringSync(why));
      }
    },
    quit: () async {
      events.add('quit');
      if (quitError != null) throw quitError;
    },
  );

  group('isInstalled', () {
    test('is the marker the setup puts beside the executable', () async {
      final subject = installer();
      expect(await subject.isInstalled(), isFalse);
      await File(
        '${root.path}${Platform.pathSeparator}${WindowsInstaller.markerName}',
      ).writeAsString('');
      expect(await subject.isInstalled(), isTrue);
    });
  });

  group('install', () {
    test('downloads, verifies, starts it, then closes the app', () async {
      final launching = <String>[];
      bool? readyAtStart;
      await installer(
        atStart: () async => readyAtStart = await File(
          '${work.path}${Platform.pathSeparator}${WindowsInstaller.readyNameOf('7')}',
        ).exists(),
      ).install(_release(), onLaunching: () => launching.add('launching'));
      // There for the window to delete before the download can start it.
      expect(readyAtStart, isTrue);
      expect(events, ['download', 'start', 'window', 'quit']);
      expect(launching, ['launching']);
      expect(
        downloaded.toString(),
        'https://github.com/DarkFlippers/qUnleashed/releases/latest/download/qunleashed_0.18.3_windows_x64.exe',
      );
      expect(
        startedExe,
        '${work.path}${Platform.pathSeparator}7-qunleashed_0.18.3_windows_x64.exe',
      );
      final request = AppUpdateRequest.tryParse(startedArgs)!;
      expect(request.appPid, 4242);
      expect(
        request.log,
        '${work.path}${Platform.pathSeparator}${WindowsInstaller.setupLogName}',
      );
      expect(
        request.ready,
        '${work.path}${Platform.pathSeparator}${WindowsInstaller.readyNameOf('7')}',
      );
      // Any argument starting with `/` would have the download run the setup
      // with no window, as it did before there was one.
      expect(startedArgs.where((a) => a.startsWith('/')), isEmpty);
      expect(startedArgs, request.toArgs());
    });

    test('gives each attempt its own files', () async {
      // One that gave up may still have its download running, which cannot
      // be written over, and its window coming, which must not take this
      // attempt's file for its own.
      await installer(attempt: '1').install(_release());
      final first = AppUpdateRequest.tryParse(startedArgs)!;
      final firstExe = startedExe;
      await installer(attempt: '2').install(_release());
      final second = AppUpdateRequest.tryParse(startedArgs)!;
      expect(startedExe, isNot(firstExe));
      expect(second.ready, isNot(first.ready));
      // The log is the last update's, whichever attempt wrote it.
      expect(second.log, first.log);
    });

    test('closes only once the window is up', () async {
      await installer(windowOpensAfter: const Duration(milliseconds: 300))
          .install(_release());
      expect(events, ['download', 'start', 'window', 'quit']);
      expect(keptLines, isEmpty);
    });

    test('waits a minute for the window by default', () {
      // Unpacking the whole app under an antivirus can come near it.
      expect(
        WindowsInstaller(quit: () async {}).windowWait,
        const Duration(seconds: 60),
      );
    });

    group('a window that does not come', () {
      final sep = Platform.pathSeparator;
      File ready() =>
          File('${work.path}$sep${WindowsInstaller.readyNameOf('7')}');
      File pending() => File('${work.path}$sep${WindowsInstaller.pendingName}');

      test('is given up on in time: the app stays, and says so', () async {
        await expectLater(
          installer(
            windowOpensAfter: null,
            windowWait: const Duration(milliseconds: 300),
          ).install(_release()),
          throwsA(
            isA<UpdateWindowException>().having(
              (e) => e.why,
              'why',
              contains('did not open within'),
            ),
          ),
        );
        expect(events, ['download', 'start']);
        // Gone, so a window that comes later closes without installing; and
        // nothing was installed for the note to report.
        expect(await ready().exists(), isFalse);
        expect(await pending().exists(), isFalse);
      });

      test('is given up on at once when the download says so', () async {
        final clock = Stopwatch()..start();
        await expectLater(
          installer(
            windowOpensAfter: null,
            downloadSays: (
              const Duration(milliseconds: 200),
              'The update window ended with code 1 without taking the update.',
            ),
            windowWait: const Duration(seconds: 5),
          ).install(_release()),
          throwsA(
            isA<UpdateWindowException>().having(
              (e) => e.why,
              'why',
              'The update window ended with code 1 without taking the update.',
            ),
          ),
        );
        expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
        expect(events, ['download', 'start']);
        expect(await ready().exists(), isFalse);
        expect(await pending().exists(), isFalse);
      });

      test('held when it gives up, is taken back all the same', () async {
        // As a scanner reading a file this fresh can hold it: the app tries
        // again, as the window does, rather than leave the file for a window
        // that may still come.
        late Future<void> released;
        await expectLater(
          installer(
            windowOpensAfter: null,
            windowWait: const Duration(milliseconds: 300),
            atStart: () async {
              final held = await holdFromDeleting(
                ready(),
                const Duration(milliseconds: 900),
              );
              released = held.released;
            },
          ).install(_release()),
          throwsA(isA<UpdateWindowException>()),
        );
        await released;
        expect(events, ['download', 'start']);
        expect(await ready().exists(), isFalse);
      });

      test('held past its tries, it stays, and says the file was', () async {
        // The one outcome where a window may still install after the app
        // said the update failed: the record has to say so.
        late Future<void> released;
        await expectLater(
          installer(
            windowOpensAfter: null,
            windowWait: const Duration(milliseconds: 300),
            atStart: () async {
              final held = await holdFromDeleting(
                ready(),
                const Duration(seconds: 4),
              );
              released = held.released;
            },
          ).install(_release()),
          throwsA(
            isA<UpdateWindowException>().having(
              (e) => e.why,
              'why',
              allOf(
                contains('did not open within'),
                contains('could not be taken back'),
              ),
            ),
          ),
        );
        await released;
        expect(events, ['download', 'start']);
      });

      test('cannot be waited on, and leaves no note', () async {
        // Something in the way of the file the window would delete.
        await Directory(ready().path).create(recursive: true);
        await expectLater(
          installer().install(_release()),
          throwsA(isA<FileSystemException>()),
        );
        expect(events, ['download']);
        expect(await pending().exists(), isFalse);
      });
    });

    test(
      'bytes that do not match the release are deleted and never run',
      () async {
        final subject = installer(bytes: utf8.encode('something else'));
        await expectLater(
          subject.install(_release()),
          throwsA(isA<UpdateIntegrityException>()),
        );
        expect(events, ['download']);
        // Whatever the download was named.
        expect(
          await work.list().where((e) => e.path.endsWith('.exe')).toList(),
          isEmpty,
        );
      },
    );

    test('a setup that cannot start leaves the app open', () async {
      final subject = installer(
        startError: const ProcessException('setup.exe', [], 'blocked', 5),
      );
      await expectLater(
        subject.install(_release()),
        throwsA(isA<ProcessException>()),
      );
      expect(events, ['download', 'start']);
    });
  });

  group('a download that fails', () {
    test('as a 404 is a release that is no longer published', () async {
      final subject = installer(
        downloadError: AppHttpException(404, 'https://example/gone.exe'),
      );
      await expectLater(
        subject.install(_release()),
        throwsA(
          isA<ReleaseGoneException>()
              .having((e) => e.track, 'track', ReleaseTrack.stable)
              .having((e) => e.url, 'url', 'https://example/gone.exe'),
        ),
      );
      expect(events, ['download']);
    });

    test('any other way is passed on as it is', () async {
      final subject = installer(downloadError: AppHttpException(503, 'x'));
      await expectLater(
        subject.install(_release()),
        throwsA(isA<AppHttpException>()),
      );
    });
  });

  group('the note of what an update was for', () {
    final sep = Platform.pathSeparator;
    File pending() => File('${work.path}$sep${WindowsInstaller.pendingName}');
    File log() => File('${work.path}$sep${WindowsInstaller.setupLogName}');

    test('is written before the setup starts', () async {
      bool? existedAtStart;
      await installer(
        atStart: () async {
          existedAtStart = await pending().exists();
        },
      ).install(_release());
      expect(existedAtStart, isTrue);
      expect(await pending().readAsString(), '0.18.3');
    });

    test('is removed when the setup cannot start', () async {
      final subject = installer(
        startError: const ProcessException('setup.exe', [], 'blocked', 5),
      );
      await expectLater(subject.install(_release()), throwsA(anything));
      expect(await pending().exists(), isFalse);
      // And so is the file for a window that will not come.
      expect(
        await File('${work.path}$sep${WindowsInstaller.readyNameOf('7')}')
            .exists(),
        isFalse,
      );
    });

    test(
      'a note that will not go does not hide why the setup did not start',
      () async {
        final subject = installer(
          atStart: () async {
            // Something holds the note: a folder in its place cannot be
            // deleted as a file.
            await pending().delete();
            await File('${pending().path}${sep}held').create(recursive: true);
          },
          startError: const ProcessException('setup.exe', [], 'blocked', 5),
        );
        await expectLater(
          subject.install(_release()),
          throwsA(isA<ProcessException>()),
        );
      },
    );

    test("the last update's log is gone before the setup starts", () async {
      await work.create(recursive: true);
      await log().writeAsString('Log closed.');
      bool? logAtStart;
      await installer(
        atStart: () async {
          logAtStart = await log().exists();
        },
      ).install(_release());
      expect(logAtStart, isFalse);
    });

    test('a setup that started but could not close the app says so', () async {
      final subject = installer(quitError: StateError('no window'));
      await expectLater(
        subject.install(_release()),
        throwsA(isA<UpdateHandoffException>()),
      );
      expect(events, ['download', 'start', 'window', 'quit']);
    });

    test('an update that took reports nothing, and the note goes', () async {
      await work.create(recursive: true);
      await pending().writeAsString('0.18.3');
      final report = await installer().takeUnfinishedUpdate(
        const AppVersion(0, 18, 3),
      );
      expect(report, isNull);
      expect(await pending().exists(), isFalse);
    });

    test('an update that did not take reports how the log ends', () async {
      await work.create(recursive: true);
      await pending().writeAsString('0.18.3');
      await log().writeAsString(
        [for (var i = 0; i < 30; i++) 'line $i'].join('\n'),
      );
      final report = await installer().takeUnfinishedUpdate(
        const AppVersion(0, 18, 2),
      );
      expect(report, contains('the setup for 0.18.3 left 0.18.2 installed'));
      expect(report, contains('line 29'));
      expect(report, contains('line 10'));
      expect(report, isNot(contains('line 9\n')));
      expect(await pending().exists(), isFalse);
      expect(
        await installer().takeUnfinishedUpdate(const AppVersion(0, 18, 2)),
        isNull,
        reason: 'read once',
      );
    });

    test('a short log is quoted whole, and a missing one is named', () async {
      await work.create(recursive: true);
      await pending().writeAsString('0.18.3');
      await log().writeAsString('one\ntwo\nthree');
      expect(
        await installer().takeUnfinishedUpdate(const AppVersion(0, 18, 2)),
        endsWith('ends:\none\ntwo\nthree'),
      );

      await pending().writeAsString('0.18.3');
      await log().delete();
      expect(
        await installer().takeUnfinishedUpdate(const AppVersion(0, 18, 2)),
        endsWith('ends:\nno setup.log'),
      );
    });

    test('a log cut off mid-character is still quoted', () async {
      await work.create(recursive: true);
      await pending().writeAsString('0.18.3');
      // The first two bytes of a three-byte character: a setup killed while
      // it wrote one.
      await log().writeAsBytes([...utf8.encode('Copying files\n'), 0xE2, 0x80]);
      final report = await installer().takeUnfinishedUpdate(
        const AppVersion(0, 18, 2),
      );
      expect(report, contains('Copying files'));
      expect(await pending().exists(), isFalse);
    });

    test('with no note there is nothing to report', () async {
      expect(
        await installer().takeUnfinishedUpdate(const AppVersion(0, 18, 2)),
        isNull,
      );
    });
  });

  group('the setup script', () {
    // windows/packaging/qunleashed.iss runs in no test and no PR job, so what
    // the two halves must agree on is checked here, from the Dart side.
    final iss = File('windows/packaging/qunleashed.iss').readAsStringSync();

    test('puts down the marker the app looks for', () {
      expect(
        iss,
        contains('#define MarkerName "${WindowsInstaller.markerName}"'),
      );
    });

    test('reads every switch of its own the update passes', () {
      final switches = const AppUpdateRequest(
        appPid: 4242,
        log: 'setup.log',
        ready: 'update-window.ready',
      ).setupSwitches;
      // Inno Setup's own switches; the rest are the script's, read in [Code].
      const builtIn = {
        'VERYSILENT',
        'SUPPRESSMSGBOXES',
        'NORESTART',
        'CLOSEAPPLICATIONS',
        'LOG',
      };
      final own = [
        for (final arg in switches)
          if (arg.substring(1).split('=').first case final name
              when !builtIn.contains(name))
            name,
      ];
      expect(own, ['WAITPID', 'RELAUNCH']);
      for (final name in own) {
        expect(iss, contains('{param:$name|'), reason: name);
      }
      expect(iss, contains("ExpandConstant('{param:RELAUNCH|0}') = '1'"));
    });
  });

  group('removeOldDownloads', () {
    test('removes installers, and keeps the log and ready files', () async {
      await work.create(recursive: true);
      final sep = Platform.pathSeparator;
      final old = File('${work.path}${sep}qunleashed_0.18.2_windows_x64.exe');
      final ready = File(
        '${work.path}$sep${WindowsInstaller.readyNameOf('1')}',
      );
      final log = File('${work.path}$sep${WindowsInstaller.setupLogName}');
      await old.writeAsString('old');
      await ready.writeAsString('');
      await log.writeAsString('log');
      await installer().removeOldDownloads();
      expect(await old.exists(), isFalse);
      // Maybe the claim of an update another copy of the app is waiting on,
      // which would read its removal as the window taking it.
      expect(await ready.exists(), isTrue);
      expect(await log.exists(), isTrue);
    });

    test('is nothing to do before the first update', () async {
      await installer().removeOldDownloads();
      expect(await work.exists(), isFalse);
    });
  });
}
