import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:dartufbt/dartufbt.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/assembler/backend_mode.dart';
import 'package:qunleashed/services/assembler/build_service.dart';

AssemblerBackendChoice _choice({
  bool platformSupported = true,
  bool localReady = true,
  bool localFaulted = false,
  AssemblerBackendPreference preference = AssemblerBackendPreference.auto,
}) => resolveAssemblerBackend(
  platformSupported: platformSupported,
  localReady: localReady,
  localFaulted: localFaulted,
  preference: preference,
);

void main() {
  test('a deployed local ufbt builds here', () {
    final choice = _choice();
    expect(choice.backend, AssemblerBackend.local);
    expect(choice.reason, AssemblerBackendReason.ready);
  });

  test('a missing SDK or toolchain moves builds to the server', () {
    final choice = _choice(localReady: false);
    expect(choice.backend, AssemblerBackend.server);
    expect(choice.reason, AssemblerBackendReason.notInstalled);
  });

  test('phones have no local ufbt at all', () {
    final choice = _choice(platformSupported: false, localReady: false);
    expect(choice.backend, AssemblerBackend.server);
    expect(choice.reason, AssemblerBackendReason.unsupported);
  });

  test('a local toolchain that failed hands the work over', () {
    final choice = _choice(localFaulted: true);
    expect(choice.backend, AssemblerBackend.server);
    expect(choice.reason, AssemblerBackendReason.faulted);
  });

  test('a pinned server is the only sticky choice', () {
    final choice = _choice(preference: AssemblerBackendPreference.server);
    expect(choice.backend, AssemblerBackend.server);
    expect(choice.reason, AssemblerBackendReason.chosen);
    // Deploying the SDK later brings automatic builds back on its own.
    expect(_choice(localReady: false).backend, AssemblerBackend.server);
    expect(_choice().backend, AssemblerBackend.local);
  });

  test('older builds stored the backend, not the preference', () {
    expect(
      AssemblerBackendPreference.parse('local'),
      AssemblerBackendPreference.auto,
    );
    expect(
      AssemblerBackendPreference.parse('server'),
      AssemblerBackendPreference.server,
    );
    expect(
      AssemblerBackendPreference.parse(null),
      AssemblerBackendPreference.auto,
    );
  });

  test('only a broken toolchain is retried on the server', () {
    expect(
      isLocalEnvironmentFailure(
        const AssemblerNotReadyException('SDK is not installed'),
      ),
      isTrue,
    );
    expect(
      isLocalEnvironmentFailure(
        const FapEnvironmentException('Toolchain binary not found: gcc'),
      ),
      isTrue,
    );
    expect(isLocalEnvironmentFailure(_noCompiler), isTrue);
    expect(
      isLocalEnvironmentFailure(const FileSystemException('state dir gone')),
      isTrue,
    );
    expect(
      isLocalEnvironmentFailure(ProcessException('arm-none-eabi-gcc', [])),
      isTrue,
    );
    expect(isLocalEnvironmentFailure(ArchiveException('bad zip')), isTrue);

    // The toolchain ran and the app did not compile: the server would fail
    // the same way, so this one is shown to the user.
    expect(
      isLocalEnvironmentFailure(
        const AssemblerBuildFailedException('gcc failed with exit code 1'),
      ),
      isFalse,
    );
    expect(
      isLocalEnvironmentFailure(
        const FapBuildException('No source files found for hello_world'),
      ),
      isFalse,
    );
    expect(isLocalEnvironmentFailure(StateError('cancelled')), isFalse);
  });

  // What it answers is installed under the catalog's name for the app, so a
  // manifest that holds more than one has to give the right one. #357
  group('a catalog build', () {
    final said = <String>[];
    setUp(said.clear);

    const tool =
        'App(appid="tool", apptype=FlipperAppType.EXTERNAL, entry_point="a")';
    const game =
        'App(appid="game", apptype=FlipperAppType.EXTERNAL, entry_point="b")';
    const level =
        'App(appid="level", apptype=FlipperAppType.PLUGIN, entry_point="c", '
        'requires=["game"], fal_embedded=True)';

    /// The name of the file a catalog that calls the app [alias] is given.
    Future<String> build(String alias, List<String> apps) async {
      final dir = Directory.systemTemp.createTempSync('catalog_app');
      addTearDown(() => dir.deleteSync(recursive: true));
      File(UfbtPaths.join(dir.path, 'application.fam'))
          .writeAsStringSync(apps.join('\n'));
      final fap = await AssemblerBuildService.buildCatalogApp(
        _BuiltAlready(dir, said),
        appDir: dir,
        alias: alias,
        outputDir: dir,
      );
      return fap.uri.pathSegments.last;
    }

    Matcher refuses(String only) => throwsA(
      isA<AssemblerBuildFailedException>()
          .having((e) => '$e', 'message', contains(only))
          .having(
            (e) => e.failure,
            'failure, as the console has it',
            isNotNull,
          ),
    );

    test('gives the app it names, and not a neighbour or a plugin', () async {
      expect(await build('game', [tool, level, game]), 'game.fap');
      expect(await build('tool', [game, level, tool]), 'tool.fap');
    });

    test('gives the only one there is under another name', () async {
      expect(await build('Game', [level, game]), 'game.fap');
    });

    test('is refused when it could be any of them', () async {
      await expectLater(
        build('other', [tool, game]),
        refuses('No app "other" to run in manifest, only tool (External), '),
      );
      expect(said.single, contains('No app "other"'), reason: 'logged once');
    });

    test('is refused when what it names is not one to run', () async {
      await expectLater(build('level', [level, game]), refuses('"level"'));
    });

    test('is refused with no app to run at all', () async {
      await expectLater(build('game2', [level]), refuses('level (Plugin)'));
    });

    // As it is, which is what sends the build to the server.
    test('lets a broken toolchain through', () async {
      await expectLater(
        build('game', [game.replaceFirst('"b"', '"no_compiler"')]),
        throwsA(same(_noCompiler)),
      );
    });

    test('says what stopped it', () async {
      await expectLater(
        build('game', [game.replaceFirst('"b"', '"broken"')]),
        throwsA(
          isA<AssemblerBuildFailedException>().having(
            (e) => e.message,
            'message',
            'game did not build',
          ),
        ),
      );
    });
  });
}

const _noCompiler = FapEnvironmentException(
  'gcc failed with exit code 1',
  output: "gcc: fatal error: cannot execute 'cc1': execvp: No such file",
);

/// The builder with the compiling left out, which needs a toolchain. An app
/// whose entry point is `broken` does not compile, and one whose entry point is
/// `no_compiler` meets a broken toolchain.
class _BuiltAlready extends FapBuilder {
  _BuiltAlready(Directory home, List<String> said)
    : super(
        logger: UfbtLogger(
          sink: (event) {
            if (event is UfbtMessageEvent &&
                event.level == UfbtLogLevel.error) {
              said.add(event.message);
            }
          },
        ),
        paths: UfbtPaths(home: home.path),
      );

  @override
  Future<FapBuildResult> build({
    required Directory appDir,
    String? appid,
    Directory? outputDir,
  }) async {
    final app = FlipperApplication.loadManifest(appDir)
        .firstWhere((app) => app.appid == appid);
    if (app.entryPoint == 'no_compiler') throw _noCompiler;
    if (app.entryPoint == 'broken') {
      return FapBuildResult(
        success: false,
        app: app,
        error: '$appid did not build',
      );
    }
    final file = '$appid.${app.artifactExtension}';
    return FapBuildResult(
      success: true,
      app: app,
      fap: File(UfbtPaths.join(outputDir!.path, file)),
    );
  }
}
