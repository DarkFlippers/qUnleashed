import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/app_update/app_version.dart';
import 'package:qunleashed/services/app_update/release_feed.dart';
import 'package:qunleashed/services/app_update/windows_installer.dart';

final _payload = utf8.encode('pretend this is an installer');
final _payloadSha = sha256.convert(_payload).toString();

ReleaseCandidate _release({String? sha, bool setup = true}) {
  const version = AppVersion(0, 18, 3);
  return ReleaseCandidate(
    track: ReleaseTrack.stable,
    version: version,
    setup: setup
        ? ReleaseAsset(
            name: 'qunleashed_0.18.3_windows_x64_setup.exe',
            sha256: sha ?? _payloadSha,
            version: version,
            kind: WindowsAssetKind.setup,
          )
        : null,
    portable: null,
  );
}

void main() {
  late Directory root;
  late Directory work;
  late List<String> events;
  late List<String> startedArgs;
  late String? startedExe;
  late Uri? downloaded;

  setUp(() async {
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
    Object? startError,
    String? exe,
  }) => WindowsInstaller(
    executablePath:
        exe ?? '${root.path}${Platform.pathSeparator}qunleashed.exe',
    workDirectory: () async => work,
    processId: 4242,
    download: (uri, path, {onProgress}) async {
      events.add('download');
      downloaded = uri;
      await File(path).writeAsBytes(bytes ?? _payload);
    },
    startDetached: (exe, args) async {
      events.add('start');
      if (startError != null) throw startError;
      startedExe = exe;
      startedArgs = args;
    },
    quit: () async => events.add('quit'),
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
    test('downloads, verifies, starts the setup, then closes the app', () async {
      final launching = <String>[];
      await installer().install(
        _release(),
        onLaunching: () => launching.add('launching'),
      );
      expect(events, ['download', 'start', 'quit']);
      expect(launching, ['launching']);
      expect(
        downloaded.toString(),
        'https://github.com/DarkFlippers/qUnleashed/releases/latest/download/qunleashed_0.18.3_windows_x64_setup.exe',
      );
      expect(
        startedExe,
        '${work.path}${Platform.pathSeparator}qunleashed_0.18.3_windows_x64_setup.exe',
      );
      expect(
        startedArgs,
        containsAll([
          '/VERYSILENT',
          '/SUPPRESSMSGBOXES',
          '/NORESTART',
          '/CLOSEAPPLICATIONS',
          '/WAITPID=4242',
          '/RELAUNCH=1',
          '/LOG=${work.path}${Platform.pathSeparator}${WindowsInstaller.setupLogName}',
        ]),
      );
    });

    test('bytes that do not match the release are deleted and never run', () async {
      final subject = installer(bytes: utf8.encode('something else'));
      await expectLater(
        subject.install(_release()),
        throwsA(isA<UpdateIntegrityException>()),
      );
      expect(events, ['download']);
      expect(
        await File(
          '${work.path}${Platform.pathSeparator}qunleashed_0.18.3_windows_x64_setup.exe',
        ).exists(),
        isFalse,
      );
    });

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

    test(
      'a release with no installer is refused before any download',
      () async {
        await expectLater(
          installer().install(_release(setup: false)),
          throwsStateError,
        );
        expect(events, isEmpty);
      },
    );
  });

  group('removeOldDownloads', () {
    test('removes installers and keeps the setup log', () async {
      await work.create(recursive: true);
      final sep = Platform.pathSeparator;
      final old = File(
        '${work.path}${sep}qunleashed_0.18.2_windows_x64_setup.exe',
      );
      final log = File('${work.path}$sep${WindowsInstaller.setupLogName}');
      await old.writeAsString('old');
      await log.writeAsString('log');
      await installer().removeOldDownloads();
      expect(await old.exists(), isFalse);
      expect(await log.exists(), isTrue);
    });

    test('is nothing to do before the first update', () async {
      await installer().removeOldDownloads();
      expect(await work.exists(), isFalse);
    });
  });
}
