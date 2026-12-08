// The Flibler screen's card for what this computer still needs to build: it
// lists the SDK and the toolchain together, so a first build does not find
// them one failure at a time, and installs both with one button.
import 'dart:async';

import 'package:dartufbt/dartufbt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/flibler/project/setup_card.dart';
import 'package:qunleashed/services/assembler/controller.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

/// What [UfbtInstaller.status] would say: the SDK there or not, and the
/// toolchain at [toolchain] - null for none - against [needs], the version
/// the SDK asks for.
UfbtStatus _status({
  required bool sdk,
  String? toolchain,
  String needs = '39',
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
    isDeployed: toolchain != null,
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
    // Each step leaves what a real one would: its part in place, and with a
    // new SDK, the toolchain version it asks for.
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
      steps.add('toolchain v${status.toolchain.version}');
      if (!toolchainWorks) return false;
      status = _status(
        sdk: status.sdkDeployed,
        toolchain: status.toolchain.version,
        needs: status.toolchain.version,
      );
      return true;
    };
    assembler.refreshStatus();
  });

  group('installMissing', () {
    test('installs the SDK, then the toolchain the new SDK asks for', () async {
      expect(await assembler.installMissing(), isTrue);
      // v40, not the v39 read before the SDK was there.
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

    test('runs once at a time, across the gap between its steps', () async {
      holdSdk = Completer<void>();
      final first = assembler.installMissing();
      expect(assembler.settingUp, isTrue);
      expect(await assembler.installMissing(), isFalse);
      holdSdk!.complete();
      expect(await first, isTrue);
      expect(steps, ['sdk', 'toolchain v40']);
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
  });
}
