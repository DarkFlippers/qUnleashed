// A failed Flibler build explains itself on the project screen.
//
// It used to be one red line, `'$error'` - "arm-none-eabi-gcc.exe failed with
// exit code 1" - with the compiler's own messages in the console and what ran
// in the log, so the screen said nothing anyone could act on. The card shows
// what kind of failure it was, what the compiler printed, and what ran.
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
import 'package:qunleashed/theme/theme.dart';

import 'firmware_fixture.dart';
import 'view_size.dart';

const _compile = FapBuildException(
  'arm-none-eabi-gcc.exe failed with exit code 1',
  output:
      "hello.c:12:5: error: unknown type name 'NfcListener'\n"
      "hello.c:40:9: warning: unused variable 'rate'",
  diagnostics: 'ran in: /sdk/scripts/ufbt\narm-none-eabi-gcc -c hello.c',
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
      final failure = FliblerBuildFailure.of(
        const AssemblerBuildFailedException(
          'arm-none-eabi-gcc.exe failed with exit code 1',
          failure: _compile,
        ),
      );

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

    test('a missing SDK is this computer too', () {
      expect(
        FliblerBuildFailure.of(
          const AssemblerNotReadyException('SDK is not installed'),
        ).kind,
        FliblerFailureKind.environment,
      );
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
    final thrown = AssemblerBuildService.failedBuild(
      const FapBuildResult(
        success: false,
        app: null,
        error: 'arm-none-eabi-gcc.exe failed with exit code 1',
        failure: _compile,
      ),
    );

    expect(thrown.message, 'arm-none-eabi-gcc.exe failed with exit code 1');
    expect(thrown.failure, same(_compile));
  });

  /// A project folder [FliblerProjectController.loadProject] accepts, and a
  /// controller whose build fails the way gcc rejecting the source does.
  FliblerProjectController failingProject() {
    SharedPreferences.setMockInitialValues({});
    final project = Directory.systemTemp.createTempSync('flibler_failure');
    addTearDown(() => project.deleteSync(recursive: true));
    File('${project.path}${Platform.pathSeparator}application.fam')
        .writeAsStringSync(
          'App(appid="hello", name="Hello", '
          'apptype=FlipperAppType.EXTERNAL, entry_point="hello_main")\n',
        );
    final controller = FliblerProjectController(
      buildProject: ({required root}) async =>
          throw AssemblerBuildFailedException(
            _compile.message,
            failure: _compile,
          ),
    );
    addTearDown(controller.dispose);
    controller.setFolder(project.path);
    return controller;
  }

  test('a failed build keeps the whole failure for the screen', () async {
    final controller = failingProject();
    expect(await controller.loadProject(), isTrue, reason: controller.error);

    expect(await controller.build(), isFalse);

    expect(controller.buildFailure?.kind, FliblerFailureKind.compile);
    expect(controller.buildFailure?.output, _compile.output);
    expect(
      controller.error,
      isNull,
      reason: 'the card shows it; the status line would say it twice',
    );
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

    testWidgets('folds what ran away until asked', (tester) async {
      await show(tester, FliblerBuildFailure.of(_compile));
      expect(shown(tester), isNot(contains('arm-none-eabi-gcc -c hello.c')));

      await tester.tap(find.text('Details'));
      await tester.pumpAndSettle();

      expect(shown(tester), contains('arm-none-eabi-gcc -c hello.c'));
      expect(shown(tester), contains('ran in: /sdk/scripts/ufbt'));
    });

    testWidgets('says a silent toolchain is not the app', (tester) async {
      await show(tester, FliblerBuildFailure.of(_silent));

      expect(
        find.text('The build tools on this computer did not work'),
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
}
