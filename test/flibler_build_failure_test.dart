// A failed Flibler build explains itself on the project screen.
//
// It used to be one red line, `'$error'` - "arm-none-eabi-gcc.exe failed with
// exit code 1" - with the compiler's own messages in the console and what ran
// in the log, so the screen said nothing anyone could act on. The card shows
// what kind of failure it was, what the compiler printed, and what ran.
import 'dart:async';
import 'dart:io';

import 'package:dartufbt/dartufbt.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:qunleashed/pages/flibler/project/build_failure.dart';
import 'package:qunleashed/pages/flibler/project/build_failure_card.dart';
import 'package:qunleashed/pages/flibler/project/controller.dart';
import 'package:qunleashed/pages/flibler/project/page.dart';
import 'package:qunleashed/services/assembler/build_service.dart';
import 'package:qunleashed/services/guarded.dart';
import 'package:qunleashed/theme/theme.dart';

import 'firmware_fixture.dart';
import 'kept_lines.dart';
import 'quiet_log.dart';
import 'view_size.dart';

const _compile = FapBuildException(
  'arm-none-eabi-gcc.exe failed with exit code 1',
  output:
      "hello.c:12:5: error: unknown type name 'NfcListener'\n"
      "hello.c:40:9: warning: unused variable 'rate'",
  diagnostics: 'ran in: /sdk/scripts/ufbt\narm-none-eabi-gcc -c hello.c',
);

/// [_compile] the way a build hands it to the project screen.
const _compileFailed = AssemblerBuildFailedException(
  'arm-none-eabi-gcc.exe failed with exit code 1',
  failure: _compile,
);

const _silent = FapToolchainException(
  'arm-none-eabi-gcc.exe failed with exit code 1',
  diagnostics:
      'it wrote nothing to stdout or stderr\n'
      'ran in: /sdk/scripts/ufbt\narm-none-eabi-gcc -c hello.c',
);

void main() {
  group('what kind of failure it was', () {
    test('a compiler that said why is the app', () {
      final failure = FliblerBuildFailure.of(_compileFailed);

      expect(failure.kind, FliblerFailureKind.compile);
      expect(failure.output, _compile.output);
      expect(failure.diagnostics, _compile.diagnostics);
    });

    test('a toolchain that said nothing is this computer', () {
      final failure = FliblerBuildFailure.of(_silent);

      expect(failure.kind, FliblerFailureKind.environment);
      expect(failure.output, isNull);
      expect(failure.diagnostics, contains('wrote nothing'));
    });

    test('a deployed SDK that is gone is this computer too', () {
      expect(
        FliblerBuildFailure.of(
          const FapEnvironmentException(
            'SDK is not deployed: components.json not found',
          ),
        ).kind,
        FliblerFailureKind.environment,
      );
    });

    test('a missing SDK is this computer too', () {
      expect(
        FliblerBuildFailure.of(
          const AssemblerNotReadyException('SDK is not installed'),
        ).kind,
        FliblerFailureKind.environment,
      );
    });

    test('so is a tool that would not start', () {
      expect(
        FliblerBuildFailure.of(
          const ProcessException('arm-none-eabi-gcc.exe', [], 'Access denied'),
        ).kind,
        FliblerFailureKind.environment,
      );
    });

    test('a file the app names that is not there is not this computer', () {
      // dartufbt's own error for a `fap_icon_assets` folder that is missing.
      // A catalog build may still go to the server on one; the card must
      // not tell the user the app is fine.
      expect(
        FliblerBuildFailure.of(
          const FileSystemException('Icons directory not found', '/app/icons'),
        ).kind,
        FliblerFailureKind.other,
      );
    });

    test('a missing header is the app, wherever the source is', () {
      const failure = FapBuildException(
        'arm-none-eabi-gcc.exe failed with exit code 1',
        output:
            r'C:\apps\hello\hello.c:1:10: fatal error: furi.h: '
            'No such file or directory',
      );

      expect(FliblerBuildFailure.of(failure).kind, FliblerFailureKind.compile);
    });

    test('a toolchain that says it cannot run its compiler is not', () {
      // What gcc prints when cc1 is gone - quarantined, say. The card must
      // not tell the user to fix the app, and shows what gcc said.
      const said =
          "arm-none-eabi-gcc.exe: fatal error: cannot execute 'cc1': "
          'CreateProcess: No such file or directory';
      final failure = FliblerBuildFailure.of(
        const FapEnvironmentException(
          'arm-none-eabi-gcc.exe failed with exit code 1',
          output: said,
        ),
      );

      expect(failure.kind, FliblerFailureKind.environment);
      expect(failure.output, said);
    });

    test('a linker that names no line of the source is neither', () {
      const failure = FapBuildException(
        'arm-none-eabi-gcc.exe failed with exit code 1',
        output:
            '/tc/bin/ld: cannot find -lfoo: No such file or directory\n'
            'collect2: error: ld returned 1 exit status',
      );

      expect(FliblerBuildFailure.of(failure).kind, FliblerFailureKind.other);
    });

    test('a refusal with nothing printed is neither', () {
      // The strict import check: dartufbt refuses the app, no tool spoke.
      final failure = FliblerBuildFailure.of(
        const FapBuildException('hello.fap: app may not be runnable'),
      );

      expect(failure.kind, FliblerFailureKind.other);
      expect(failure.message, 'hello.fap: app may not be runnable');
    });

    test('the copy holds everything a bug report needs', () {
      final report = FliblerBuildFailure.of(_compile).report;

      expect(report, contains(_compile.message));
      expect(report, contains("unknown type name 'NfcListener'"));
      expect(report, contains('arm-none-eabi-gcc -c hello.c'));
    });
  });

  test('a build that returned a failure throws it whole', () {
    expect(
      () => AssemblerBuildService.builtFap(
        const FapBuildResult(
          success: false,
          app: null,
          error: 'arm-none-eabi-gcc.exe failed with exit code 1',
          failure: _compile,
        ),
      ),
      throwsA(
        isA<AssemblerBuildFailedException>()
            .having(
              (e) => e.message,
              'message',
              'arm-none-eabi-gcc.exe failed with exit code 1',
            )
            .having((e) => e.failure, 'failure', same(_compile)),
      ),
    );
  });

  test('a build that made its fap answers it', () {
    final fap = File('hello.fap');

    expect(
      AssemblerBuildService.builtFap(
        FapBuildResult(success: true, app: null, fap: fap),
      ),
      same(fap),
    );
  });

  /// A project folder [FliblerProjectController.loadProject] accepts, and a
  /// controller whose build fails as [buildProject] does - by default, the
  /// way gcc rejecting the source does.
  FliblerProjectController failingProject({FliblerBuild? buildProject}) {
    SharedPreferences.setMockInitialValues({});
    final project = Directory.systemTemp.createTempSync('flibler_failure');
    addTearDown(() => project.deleteSync(recursive: true));
    File('${project.path}${Platform.pathSeparator}application.fam')
        .writeAsStringSync(
          'App(appid="hello", name="Hello", '
          'apptype=FlipperAppType.EXTERNAL, entry_point="hello_main")\n',
        );
    final controller = FliblerProjectController(
      buildProject:
          buildProject ?? ({required root}) async => throw _compileFailed,
    );
    addTearDown(controller.dispose);
    controller.setFolder(project.path);
    return controller;
  }

  test('a failed build keeps the whole failure for the screen', () async {
    final controller = failingProject();
    expect(await controller.loadProject(), isTrue, reason: controller.error);
    recordKeptLines();

    expect(await controller.build(), isFalse);

    // dartufbt kept it before returning it as a result, without the output:
    // that quotes the app's source, and kept lines go to Sentry.
    expect(keptAbout(_compile.message), isEmpty, reason: 'kept twice');
    expect(keptAbout('unknown type name'), isEmpty);

    expect(controller.buildFailure?.kind, FliblerFailureKind.compile);
    expect(controller.buildFailure?.output, _compile.output);
    expect(
      controller.error,
      isNull,
      reason: 'the card shows it; the status line would say it twice',
    );
  });

  group('a manifest that changed since it was loaded', () {
    late FliblerProjectController controller;
    late File manifest;
    late int builds;

    setUp(() async {
      builds = 0;
      controller = failingProject(
        buildProject: ({required root}) async {
          builds++;
          throw const AssemblerBuildFailedException('no manifest there');
        },
      );
      expect(await controller.loadProject(), isTrue, reason: controller.error);
      manifest = File(
        '${controller.folderPath}${Platform.pathSeparator}application.fam',
      );
      recordKeptLines();
    });

    test('and is broken is a failed build', () async {
      manifest.writeAsStringSync('App(appid="Not Valid")');

      expect(await controller.build(), isFalse);

      expect(controller.buildFailure?.message, contains('Invalid appid'));
      expect(keptAbout('Invalid appid'), hasLength(1));
      expect(builds, 0);
    });

    // The build has a translated sentence for it.
    test('and is gone is for the build to say', () async {
      manifest.deleteSync();

      expect(await controller.build(), isFalse);

      expect(controller.buildFailure?.message, 'no manifest there');
      expect(builds, 1);
    });
  });

  test(
    'a failure goes when the next build starts, and with the project',
    () async {
      var builds = 0;
      final second = Completer<List<FapBuildResult>>();
      final controller = failingProject(
        buildProject: ({required root}) async {
          if (++builds == 1) {
            throw _compileFailed;
          }
          return second.future;
        },
      );
      expect(await controller.loadProject(), isTrue, reason: controller.error);
      await controller.build();
      expect(controller.buildFailure, isNotNull);

      final building = controller.build();
      expect(
        controller.buildFailure,
        isNull,
        reason: 'the old failure would sit beside a build that is running',
      );
      second.completeError(_compileFailed);
      await building;
      expect(controller.buildFailure, isNotNull);

      controller.setFolder(Directory.systemTemp.path);
      expect(controller.buildFailure, isNull, reason: 'another project');
    },
  );

  test('a file error in a project leaves local builds on', () async {
    // An icon folder the manifest names and that is not there. Marking the
    // local toolchain faulted would send every catalog build to the server.
    final controller = failingProject(
      buildProject: ({required root}) async => throw const FileSystemException(
        'Icons directory not found',
        '/app/icons',
      ),
    );
    expect(await controller.loadProject(), isTrue, reason: controller.error);
    recordKeptLines();

    await quietlyAsync(controller.build);

    expect(controller.buildFailure?.kind, FliblerFailureKind.other);
    // markLocalFault logs this before its once-a-session flag, so the check
    // holds in any order - CI shuffles, and another test sets the flag.
    expect(keptAbout('Icons directory not found'), isNotEmpty);
    expect(keptAbout('Local builds are unavailable'), isEmpty);
  });

  test('an environment failure is kept once', () async {
    final controller = failingProject(
      buildProject: ({required root}) async =>
          throw const AssemblerNotReadyException('SDK is not installed'),
    );
    expect(await controller.loadProject(), isTrue, reason: controller.error);
    recordKeptLines();

    await quietlyAsync(controller.build);

    expect(keptAbout('SDK is not installed'), hasLength(1));
  });

  testWidgets('the project screen shows the card after a failed build', (
    tester,
  ) async {
    sizeView(tester, const Size(900, 1600));
    final controller = failingProject();
    await tester.runAsync(controller.loadProject);
    final (device, _) = mountedDevice();
    await tester.pumpWidget(
      wrapWithDevice(FliblerProjectPage(controller: controller), device),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FliblerBuildFailureCard), findsNothing);

    await tester.tap(find.text('BUILD'));
    await tester.pumpAndSettle();

    expect(find.byType(FliblerBuildFailureCard), findsOneWidget);
    expect(find.text('The app did not compile'), findsOneWidget);
    // The card's own copy is a SelectableText; a plain Text with the same
    // words is the status line under the button, saying it a second time.
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Text && widget.data == _compile.message,
      ),
      findsNothing,
    );

    await closeDevice(tester, device);
  });

  group('the card', () {
    Future<void> show(
      WidgetTester tester,
      FliblerBuildFailure failure, {
      VoidCallback? onOpenConsole,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
          home: Scaffold(
            body: SingleChildScrollView(
              child: FliblerBuildFailureCard(
                failure: failure,
                onOpenConsole: onOpenConsole ?? () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    String shown(WidgetTester tester) => tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((text) => text.data ?? text.textSpan!.toPlainText())
        .join('\n');

    testWidgets('says the app did not compile, and shows what gcc said', (
      tester,
    ) async {
      await show(tester, FliblerBuildFailure.of(_compile));

      expect(find.text('The app did not compile'), findsOneWidget);
      expect(shown(tester), contains(_compile.message));
      expect(
        shown(tester),
        contains("hello.c:12:5: error: unknown type name 'NfcListener'"),
      );
      expect(
        shown(tester),
        contains("hello.c:40:9: warning: unused variable 'rate'"),
        reason: 'the whole output, not its first line',
      );
    });

    testWidgets('colours a line by what gcc called it', (tester) async {
      await show(tester, FliblerBuildFailure.of(_compile));
      final colors = tester
          .element(find.byType(FliblerBuildFailureCard))
          .appColors;
      final spans = <String, Color?>{};
      for (final text in tester.widgetList<SelectableText>(
        find.byType(SelectableText),
      )) {
        text.textSpan?.visitChildren((span) {
          if (span is TextSpan && span.text != null) {
            spans[span.text!.trim()] = span.style?.color;
          }
          return true;
        });
      }

      expect(
        spans["hello.c:12:5: error: unknown type name 'NfcListener'"],
        colors.danger,
      );
      expect(
        spans["hello.c:40:9: warning: unused variable 'rate'"],
        Colors.amber.shade600,
      );
    });

    testWidgets('reads Windows line ends as line ends', (tester) async {
      await show(
        tester,
        FliblerBuildFailure.of(
          FapBuildException(
            _compile.message,
            output:
                'hello.c:1:1: error: one\r\n'
                'hello.c:2:1: warning: two',
          ),
        ),
      );

      expect(shown(tester), contains('one\nhello.c:2:1'));
      expect(shown(tester), isNot(contains('\r')));
    });

    testWidgets('folds what ran away until asked, while the failure lasts', (
      tester,
    ) async {
      const command = 'arm-none-eabi-gcc -c hello.c';
      final failure = FliblerBuildFailure.of(_compile);
      await show(tester, failure);
      expect(shown(tester), isNot(contains(command)));

      await tester.tap(find.text('Details'));
      await tester.pumpAndSettle();
      expect(shown(tester), contains(command));
      expect(shown(tester), contains('ran in: /sdk/scripts/ufbt'));

      // The page rebuilds on DeviceScope's five-second battery poll.
      await show(tester, failure);
      expect(shown(tester), contains(command));

      await show(tester, FliblerBuildFailure.of(_compile));
      expect(shown(tester), isNot(contains(command)), reason: 'a new failure');
    });

    testWidgets('scrolls a long output on desktop', (tester) async {
      final output = [
        for (var line = 1; line <= 80; line++)
          'hello.c:$line:5: error: unknown type name',
      ].join('\n');
      await show(
        tester,
        FliblerBuildFailure.of(
          FapBuildException(_compile.message, output: output),
        ),
      );
      final pane = find.descendant(
        of: find.byType(FliblerBuildFailureCard),
        matching: find.byType(SingleChildScrollView),
      );

      await tester.drag(pane, const Offset(0, -200));
      await tester.pumpAndSettle();

      // A scrollbar with no controller of its own reads the route's,
      // which this pane never attaches to on desktop.
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('says a silent toolchain is not the app', (tester) async {
      await show(tester, FliblerBuildFailure.of(_silent));

      expect(
        find.text(
          'The build tools on this computer are missing or not working',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('not a problem with the app'), findsOneWidget);
      expect(find.text('The app did not compile'), findsNothing);
    });

    testWidgets('copies the whole report', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final failure = FliblerBuildFailure.of(_compile);
      await show(tester, failure);

      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      expect(copied, failure.report);
    });

    testWidgets('opens the console', (tester) async {
      var opened = 0;
      await show(
        tester,
        FliblerBuildFailure.of(_compile),
        onOpenConsole: () => opened++,
      );

      await tester.tap(find.text('Open console'));
      await tester.pumpAndSettle();

      expect(opened, 1);
    });
  });

  // The only test here that spends AssemblerController's once-a-run latch.
  // It also leaves local builds marked faulted, so no other test may read
  // that flag: CI shuffles the order.
  test('a silent toolchain is this computer, and raised as an issue', () async {
    final raised = <Object>[];
    guardedFailureSink = (what, verb, error, stack) => raised.add(error);
    addTearDown(() => guardedFailureSink = null);
    final controller = failingProject(
      buildProject: ({required root}) async => throw _silent,
    );
    expect(await controller.loadProject(), isTrue, reason: controller.error);

    await quietlyAsync(controller.build);

    expect(controller.buildFailure?.kind, FliblerFailureKind.environment);
    expect(raised, [same(_silent)]);
  });
}
