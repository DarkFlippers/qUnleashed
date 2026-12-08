// What this computer still needs to build, on the Flibler screen: the card
// lists the SDK and the toolchain together, so a first build does not find
// them one failure at a time, and AssemblerController.installMissing
// installs whichever is missing with one button.
import 'dart:async';

import 'package:dartufbt/dartufbt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/notification.dart';
import 'package:qunleashed/components/progress_button.dart';
import 'package:qunleashed/pages/flibler/project/controller.dart';
import 'package:qunleashed/pages/flibler/project/page.dart';
import 'package:qunleashed/pages/flibler/project/setup_card.dart';
import 'package:qunleashed/services/assembler/controller.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firmware_fixture.dart';
import 'view_size.dart';

/// What [UfbtInstaller.status] would say: the SDK there or not, and the
/// toolchain at [toolchain] - null for none - against [needs], the version
/// the SDK asks for, or ufbt's fallback when there is no SDK.
UfbtStatus _status({
  required bool sdk,
  String? toolchain,
  String needs = '39',
  bool toolchainThere = false,
}) => UfbtStatus(
  stateDir: '',
  downloadDir: '',
  toolchainDir: '',
  sdkDir: '',
  previousTask: sdk
      ? SdkDeployTask(hwTarget: 'f7', params: const {'version': '0.88.1'})
      : null,
  toolchain: UfbtToolchainInfo(
    archDir: '',
    version: needs,
    url: '',
    installedVersion: toolchain,
    isDeployed: toolchain != null || toolchainThere,
  ),
);

void main() {
  final l10n = l10nGlobal;
  final assembler = AssemblerController.instance;
  late UfbtStatus status;
  late List<String> steps;
  late bool sdkWorks;
  late bool toolchainWorks;
  late Completer<void>? holdSdk;

  setUp(() {
    // The assembler is one for the whole file: a test that leaves it mid-run
    // or failed would show up as the next test's card being wrong.
    expect(assembler.settingUp, isFalse, reason: 'leaked from a test');
    expect(assembler.busy, isFalse, reason: 'leaked from a test');
    status = _status(sdk: false);
    steps = [];
    sdkWorks = true;
    toolchainWorks = true;
    holdSdk = null;
    final readStatus = assembler.readStatus;
    final sdkStep = assembler.installSdkStep;
    final toolchainStep = assembler.installToolchainStep;
    addTearDown(() {
      assembler.readStatus = readStatus;
      assembler.installSdkStep = sdkStep;
      assembler.installToolchainStep = toolchainStep;
    });
    assembler.readStatus = () => status;
    // Each step leaves on disk what a real one would: its part in place and,
    // with a new SDK, the toolchain version it asks for. Unlike a real step
    // it neither holds busy nor reads the status again afterwards, so what
    // installMissing decides comes from its own reads.
    assembler.installSdkStep = () async {
      steps.add('sdk');
      await holdSdk?.future;
      if (!sdkWorks) return false;
      status = _status(
        sdk: true,
        toolchain: status.toolchain.installedVersion,
        needs: '40',
      );
      return true;
    };
    assembler.installToolchainStep = () async {
      // The version as the assembler last read it, not this test's own: v39
      // here would be a toolchain for the SDK before the one just installed.
      steps.add('toolchain v${assembler.status!.toolchain.version}');
      if (!toolchainWorks) return false;
      status = _status(
        sdk: status.sdkDeployed,
        toolchain: status.toolchain.version,
        needs: status.toolchain.version,
      );
      return true;
    };
    // A failure left by the last test is cleared by the first ready read.
    status = _status(sdk: true, toolchain: '39');
    assembler.refreshStatus();
    status = _status(sdk: false);
    assembler.refreshStatus();
  });

  group('installMissing', () {
    test('installs the SDK, then the toolchain the new SDK asks for', () async {
      expect(await assembler.installMissing(), isTrue);
      expect(steps, ['sdk', 'toolchain v40']);
      expect(assembler.localReady, isTrue);
      expect(assembler.setupFailed, isFalse);
      expect(assembler.settingUp, isFalse);
    });

    test('skips a toolchain the new SDK finds already in place', () async {
      // Before the SDK, the version it needs is ufbt's fallback, which the
      // toolchain here is not: read again after the SDK, it is.
      status = _status(sdk: false, toolchain: '40', needs: '39');
      expect(await assembler.installMissing(), isTrue);
      expect(steps, ['sdk']);
    });

    test('installs only what is missing', () async {
      status = _status(sdk: true, toolchain: '38', needs: '39');
      expect(await assembler.installMissing(), isTrue);
      expect(steps, ['toolchain v39']);

      steps.clear();
      expect(await assembler.installMissing(), isTrue);
      expect(steps, isEmpty);
    });

    test('stops at the first that fails, and says it failed', () async {
      sdkWorks = false;
      expect(await assembler.installMissing(), isFalse);
      // A toolchain without the SDK would be the fallback version's.
      expect(steps, ['sdk']);
      expect(assembler.setupFailed, isTrue);

      sdkWorks = true;
      toolchainWorks = false;
      steps.clear();
      expect(await assembler.installMissing(), isFalse);
      expect(steps, ['sdk', 'toolchain v40']);
      expect(assembler.setupFailed, isTrue);

      toolchainWorks = true;
      expect(await assembler.installMissing(), isTrue);
      expect(assembler.setupFailed, isFalse);
    });

    test('is ready only when the status says so, not the steps', () async {
      // A step that says it worked and put nothing in place.
      assembler.installToolchainStep = () async => true;
      final before = assembler.lines.length;
      expect(await assembler.installMissing(), isFalse);
      expect(assembler.setupFailed, isTrue);
      // The card points at the console, so the console has to say it.
      expect(
        assembler.lines.skip(before).map((line) => line.text).join('\n'),
        contains('still not ready to build'),
      );
    });

    test('forgets a failure once a read finds both parts in place', () async {
      sdkWorks = false;
      expect(await assembler.installMissing(), isFalse);
      expect(assembler.setupFailed, isTrue);
      // Installed from the settings page instead.
      status = _status(sdk: true, toolchain: '39');
      assembler.refreshStatus();
      expect(assembler.setupFailed, isFalse);
    });

    test('ends the run when a step throws', () async {
      assembler.installSdkStep = () async => throw StateError('disk full');
      await expectLater(assembler.installMissing(), throwsStateError);
      expect(assembler.settingUp, isFalse);
      expect(assembler.setupFailed, isTrue);
    });

    test('runs once at a time, across the gap between its steps', () async {
      holdSdk = Completer<void>();
      final first = assembler.installMissing();
      expect(assembler.settingUp, isTrue);
      // The stand-in never sets busy, so while it waits the assembler looks
      // as it does between two real steps: only settingUp turns this away.
      final second = assembler.installMissing();
      expect(steps, ['sdk']);
      expect(await second, isFalse);
      holdSdk!.complete();
      expect(await first, isTrue);
      expect(steps, ['sdk', 'toolchain v40']);
    });

    test('does not start while the assembler is busy', () async {
      final hold = Completer<void>();
      final build = assembler.runBuild('test', () => hold.future);
      expect(await assembler.installMissing(), isFalse);
      expect(steps, isEmpty);
      expect(assembler.settingUp, isFalse);
      expect(assembler.setupFailed, isFalse);
      hold.complete();
      await build;
    });

    test('is no failure when another job takes the assembler between its '
        'steps', () async {
      // The settings page's download, pressed in the gap: the real toolchain
      // step is then turned away as busy, which this stands in for.
      final hold = Completer<void>();
      late Future<void> other;
      assembler.installToolchainStep = () async {
        other = assembler.runBuild('settings', () => hold.future);
        return false;
      };
      final before = assembler.lines.length;
      expect(await assembler.installMissing(), isFalse);
      expect(assembler.setupFailed, isFalse);
      expect(
        assembler.lines.skip(before).map((line) => line.text).join('\n'),
        contains('Not installing the toolchain'),
      );
      hold.complete();
      await other;
    });

    test('a step that failed says why in the console', () {
      // The toolchain's unpacking fails its task with the reason and returns
      // false; ufbt's console prints that as an empty line.
      final before = assembler.lines.length;
      assembler.logger.progress('').fail(message: 'No space left on device');
      expect(
        assembler.lines.skip(before).map((line) => line.text),
        contains('No space left on device'),
      );
    });
  });

  group('the card', () {
    late int installs;
    late int consoles;

    Future<void> show(WidgetTester tester) async {
      sizeView(tester, const Size(900, 900));
      installs = 0;
      consoles = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: assembler,
              builder: (context, _) => FliblerSetupCard(
                assembler: assembler,
                onInstall: () {
                  installs++;
                  assembler.installMissing();
                },
                onOpenConsole: () => consoles++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('lists both parts at once, with what they download', (
      tester,
    ) async {
      await show(tester);
      expect(find.text(l10n.fliblerGroupThisComputer), findsOneWidget);
      expect(find.text('SDK'), findsOneWidget);
      expect(find.text(l10n.fliblerStatusToolchain), findsOneWidget);
      expect(find.text(l10n.fliblerNotInstalled), findsNWidgets(2));
      expect(
        find.text(
          l10n.fliblerSetupHint(
            FliblerSetupCard.sdkMegabytes + FliblerSetupCard.toolchainMegabytes,
          ),
        ),
        findsOneWidget,
      );
      expect(find.text(l10n.fliblerSetupInstall), findsOneWidget);
      expect(find.text(l10n.fliblerFailureOpenConsole), findsNothing);
    });

    testWidgets('an old toolchain is named with the one it needs', (
      tester,
    ) async {
      status = _status(sdk: true, toolchain: '38', needs: '39');
      assembler.refreshStatus();
      await show(tester);
      expect(find.text('0.88.1 · f7'), findsOneWidget);
      expect(find.text('v38 → v39'), findsOneWidget);
      expect(
        find.text(l10n.fliblerSetupHint(FliblerSetupCard.toolchainMegabytes)),
        findsOneWidget,
      );
    });

    testWidgets('a toolchain with no version of its own reads v?', (
      tester,
    ) async {
      status = _status(sdk: true, toolchainThere: true);
      assembler.refreshStatus();
      await show(tester);
      expect(find.text('v? → v39'), findsOneWidget);
    });

    testWidgets('counts only the SDK when the toolchain is in place', (
      tester,
    ) async {
      status = _status(sdk: false, toolchain: '39');
      assembler.refreshStatus();
      await show(tester);
      expect(find.text('v39'), findsOneWidget);
      expect(find.text(l10n.fliblerNotInstalled), findsOneWidget);
      expect(
        find.text(l10n.fliblerSetupHint(FliblerSetupCard.sdkMegabytes)),
        findsOneWidget,
      );
    });

    testWidgets('is not there once both are in place', (tester) async {
      status = _status(sdk: true, toolchain: '39');
      assembler.refreshStatus();
      await show(tester);
      expect(find.text(l10n.fliblerGroupThisComputer), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('shows the download running, then goes', (tester) async {
      holdSdk = Completer<void>();
      await show(tester);
      await tester.tap(find.text(l10n.fliblerSetupInstall));
      await tester.pump();
      expect(installs, 1);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text(l10n.fliblerSetupInstall), findsNothing);

      holdSdk!.complete();
      await tester.pumpAndSettle();
      expect(steps, ['sdk', 'toolchain v40']);
      expect(find.text(l10n.fliblerGroupThisComputer), findsNothing);
    });

    testWidgets('a failure offers Retry and the console', (tester) async {
      toolchainWorks = false;
      await show(tester);
      await tester.tap(find.text(l10n.fliblerSetupInstall));
      await tester.pumpAndSettle();
      expect(find.text(l10n.fliblerSetupFailed), findsOneWidget);
      // The SDK went in; what is still missing is said as it is now.
      expect(find.text('0.88.1 · f7'), findsOneWidget);
      expect(find.text(l10n.fliblerNotInstalled), findsOneWidget);

      await tester.tap(find.text(l10n.fliblerFailureOpenConsole));
      expect(consoles, 1);

      toolchainWorks = true;
      await tester.tap(find.text(l10n.commonRetry));
      await tester.pumpAndSettle();
      expect(installs, 2);
      expect(find.text(l10n.fliblerGroupThisComputer), findsNothing);
    });

    testWidgets('cannot be pressed while the assembler is busy', (
      tester,
    ) async {
      final hold = Completer<void>();
      final build = assembler.runBuild('test', () => hold.future);
      await show(tester);
      final button = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(button.onPressed, isNull);

      hold.complete();
      await tester.pumpAndSettle();
      await build;
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull,
      );
    });
  });

  testWidgets('on the project screen it comes first, holds Build while it '
      'runs, and says when it is done', (tester) async {
    sizeView(tester, const Size(900, 1600));
    SharedPreferences.setMockInitialValues({});
    final controller = FliblerProjectController();
    addTearDown(controller.dispose);
    final (device, _) = mountedDevice();
    holdSdk = Completer<void>();
    await tester.pumpWidget(
      wrapWithDevice(FliblerProjectPage(controller: controller), device),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text(l10n.fliblerGroupThisComputer)).dy,
      lessThan(tester.getTopLeft(find.byType(TextField).first).dy),
    );

    await tester.tap(find.text(l10n.fliblerSetupInstall));
    await tester.pump();
    // A download is no build: Build waits, rather than spinning as one.
    final build = tester.widget<ProgressButton>(find.byType(ProgressButton));
    expect(build.text, l10n.fliblerBuildAction);
    expect(build.onPressed, isNull);
    expect(build.indeterminate, isFalse);

    holdSdk!.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.fliblerSetupDone), findsOneWidget);
    expect(find.text(l10n.fliblerGroupThisComputer), findsNothing);

    await tester.pump(QNotification.defaultDuration * 2);
    await tester.pumpAndSettle();
    await closeDevice(tester, device);
  });
}
