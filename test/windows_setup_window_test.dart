// The window the Windows download opens before the app: what each step shows,
// at the window's own fixed size, and that each button reaches the
// controller.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/windows_setup/setup_window.dart';
import 'package:qunleashed/services/app_update/app_version.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/windows_setup/controller.dart';
import 'package:qunleashed/services/windows_setup/installed_copy.dart';
import 'package:qunleashed/services/windows_setup/switches.dart';
import 'package:qunleashed/services/windows_setup/uninstall.dart';
import 'package:qunleashed/theme/theme.dart';

import 'view_size.dart';

void main() {
  final l10n = l10nGlobal;
  late Directory dir;
  late int exitCode;
  late Completer<void>? holdSetup;
  late Object? runError;
  late InstalledCopy? afterInstall;
  late Object? openError;
  late List<String> started;
  late int quits;
  late int justRuns;

  late InstalledCopy copy;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('qu_setup_window_test_');
    copy = InstalledCopy(
      directory: '${dir.path}${Platform.pathSeparator}installed',
      version: AppVersion.tryParse('0.19.0-dev.100'),
    );
    // Whole, since Open checks for the snapshot before it starts the copy.
    await File(
      [
        copy.directory,
        ...InstalledCopy.snapshotPath,
      ].join(Platform.pathSeparator),
    ).create(recursive: true);
    exitCode = 0;
    holdSetup = null;
    runError = null;
    afterInstall = copy;
    openError = null;
    started = [];
    quits = 0;
    justRuns = 0;
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  WindowsSetupController controller({
    InstalledCopy? installed,
    String? willNotStart,
    AppUpdateRequest? update,
    String version = '0.19.0-dev.120',
  }) => WindowsSetupController(
    executablePath: '${dir.path}${Platform.pathSeparator}qunleashed.exe',
    installed: installed,
    version: AppVersion.tryParse(version),
    installedWillNotStart: willNotStart,
    update: update,
    onJustRun: () async => justRuns++,
    quit: () async => quits++,
    readInstalled: () async => afterInstall,
    run: (executable, args) async {
      await holdSetup?.future;
      if (runError case final error?) throw error;
      return exitCode;
    },
    start: (executable, args) async {
      if (openError case final error?) throw error;
      started.add(executable);
    },
  );

  /// [settle] false for a step with an open-ended bar, which never settles.
  Future<void> show(
    WidgetTester tester,
    WindowsSetupController c, {
    bool settle = true,
  }) async {
    sizeView(tester, setupWindowSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        home: WindowsSetupPage(controller: c, version: '0.19.0-dev · 120'),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  AppUpdateRequest update() => AppUpdateRequest(
    appPid: 4242,
    log: '${dir.path}${Platform.pathSeparator}setup.log',
    ready: '${dir.path}${Platform.pathSeparator}update-window.ready',
  );

  // Behind some taps is real file I/O - the log read after a failure, the
  // installed copy's snapshot Open checks for - which never completes on the
  // test's fake clock. So the tap is made on the real one, and waited on
  // until [done].
  Future<void> tapUntil(
    WidgetTester tester,
    String label,
    bool Function() done,
  ) async {
    await tester.runAsync(() async {
      await tester.tap(find.text(label));
      for (var i = 0; i < 500 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(done(), isTrue, reason: 'after tapping $label');
    await tester.pumpAndSettle();
  }

  testWidgets('a first run offers Install, Just run and Cancel', (
    tester,
  ) async {
    await show(tester, controller());
    expect(find.text('qUnleashed'), findsOneWidget);
    expect(find.text('0.19.0-dev · 120'), findsOneWidget);
    expect(find.text(l10n.windowsSetupInstallTitle), findsOneWidget);
    expect(find.text(l10n.windowsSetupInstallBody), findsOneWidget);
    expect(find.text(l10n.windowsSetupInstall), findsOneWidget);
    expect(find.text(l10n.windowsSetupJustRun), findsOneWidget);
    expect(find.text(l10n.commonCancel), findsOneWidget);
  });

  testWidgets('an older copy is offered the update, named', (tester) async {
    await show(tester, controller(installed: copy));
    expect(find.text(l10n.windowsSetupUpdateTitle), findsOneWidget);
    expect(
      find.text(l10n.windowsSetupUpdateBody('0.19.0-dev · 100')),
      findsOneWidget,
    );
    expect(find.text(l10n.windowsSetupUpdate), findsOneWidget);
  });

  testWidgets('this version installed asks, with Open and Reinstall', (
    tester,
  ) async {
    final c = controller(installed: copy, version: '0.19.0-dev.100');
    await show(tester, c);
    expect(find.text(l10n.windowsSetupInstalledTitle), findsOneWidget);
    expect(
      find.text(l10n.windowsSetupInstalledBody('0.19.0-dev · 100')),
      findsOneWidget,
    );
    expect(find.text(l10n.windowsSetupUpdate), findsNothing);
    for (final label in [
      l10n.commonCancel,
      l10n.windowsSetupJustRun,
      l10n.windowsSetupReinstall,
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    // Open is the main button, and Reinstall beside it is not.
    expect(find.byType(FilledButton), findsOneWidget);
    expect(
      find.widgetWithText(FilledButton, l10n.windowsSetupOpen),
      findsOneWidget,
    );

    await tapUntil(tester, l10n.windowsSetupOpen, () => quits == 1);
    expect(started, [copy.executable]);
  });

  testWidgets(
    'Enter opens a newer copy, rather than putting this one over it',
    (tester) async {
      final c = controller(installed: copy, version: '0.18.2');
      await show(tester, c);
      await tester.runAsync(() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        for (var i = 0; i < 500 && quits == 0; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      expect(quits, 1, reason: 'Enter did not open it');
      expect(started, [copy.executable]);
      // Reinstall would have moved it on, to Installing and then Ready.
      expect(c.step, SetupStep.choose);
    },
  );

  testWidgets('a newer copy installed is named as newer', (tester) async {
    await show(tester, controller(installed: copy, version: '0.18.2'));
    expect(
      find.text(l10n.windowsSetupInstalledNewerBody('0.19.0-dev · 100')),
      findsOneWidget,
    );
    expect(find.text(l10n.windowsSetupReinstall), findsOneWidget);
    expect(find.text(l10n.windowsSetupOpen), findsOneWidget);
  });

  testWidgets('Reinstall over this version reads Installing', (tester) async {
    holdSetup = Completer<void>();
    await show(tester, controller(installed: copy, version: '0.19.0-dev.100'));
    await tester.tap(find.text(l10n.windowsSetupReinstall));
    await tester.pump();
    expect(find.text(l10n.windowsSetupInstalling), findsOneWidget);
    expect(find.text(l10n.windowsSetupUpdating), findsNothing);
    holdSetup!.complete();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text(l10n.windowsSetupReadyTitle), findsOneWidget);
  });

  testWidgets('an Open that fails turns the window into the repair', (
    tester,
  ) async {
    openError = const ProcessException('qunleashed.exe', [], 'blocked', 5);
    final c = controller(installed: copy, version: '0.19.0-dev.100');
    await show(tester, c);
    await tapUntil(
      tester,
      l10n.windowsSetupOpen,
      () => c.offer == SetupOffer.repair,
    );
    expect(find.text(l10n.windowsSetupRepairTitle), findsOneWidget);
    expect(find.textContaining('blocked'), findsOneWidget);
    expect(find.text(l10n.windowsSetupOpen), findsNothing);
    expect(
      find.widgetWithText(FilledButton, l10n.windowsSetupReinstall),
      findsOneWidget,
    );
    expect(quits, 0);
  });

  testWidgets('an update reads Updating, and the X waits for it, saying so', (
    tester,
  ) async {
    holdSetup = Completer<void>();
    final c = controller(installed: copy);
    await show(tester, c);
    await tester.tap(find.text(l10n.windowsSetupUpdate));
    await tester.pump();
    expect(find.text(l10n.windowsSetupUpdating), findsOneWidget);
    expect(find.text(l10n.windowsSetupInstalling), findsNothing);
    expect(find.text(l10n.windowsSetupClosesWhenDone), findsNothing);
    // Chosen here, so it ends on Open rather than opening by itself.
    expect(find.text(l10n.windowsSetupUpdatingBody), findsNothing);

    await c.cancel();
    await tester.pump();
    expect(find.text(l10n.windowsSetupClosesWhenDone), findsOneWidget);
    expect(quits, 0);

    holdSetup!.complete();
    await tester.runAsync(() async {
      for (var i = 0; i < 500 && quits == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(quits, 1);
  });

  testWidgets("the app's own update opens at Updating, with no buttons", (
    tester,
  ) async {
    final c = controller(update: update());
    // The bar runs until the process ends.
    await show(tester, c, settle: false);
    expect(find.text(l10n.windowsSetupUpdating), findsOneWidget);
    expect(find.text(l10n.windowsSetupUpdatingBody), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byType(ButtonStyleButton), findsNothing);
  });

  testWidgets("a failed update offers Retry and Close, and not Just run", (
    tester,
  ) async {
    exitCode = 5;
    final c = controller(update: update());
    // The ready file and the log are real I/O, which the fake clock never
    // finishes.
    await tester.runAsync(() async {
      await File(c.update!.ready).create();
      await c.startUpdate();
    });
    await show(tester, c);
    expect(find.text(l10n.windowsSetupFailedTitle), findsOneWidget);
    expect(find.text(l10n.commonRetry), findsOneWidget);
    expect(find.text(l10n.commonClose), findsOneWidget);
    expect(find.text(l10n.windowsSetupJustRun), findsNothing);
  });

  testWidgets('a copy missing a file fails the install, for Retry', (
    tester,
  ) async {
    final c = controller();
    await show(tester, c);
    await tapUntil(
      tester,
      l10n.windowsSetupInstall,
      () => c.step == SetupStep.ready,
    );
    await tester.runAsync(
      () => File(
        [
          copy.directory,
          ...InstalledCopy.snapshotPath,
        ].join(Platform.pathSeparator),
      ).delete(),
    );
    await tapUntil(
      tester,
      l10n.windowsSetupOpen,
      () => c.step == SetupStep.failed,
    );
    // Not the Start menu, which starts the same copy.
    expect(find.text(l10n.windowsSetupFailedMissingFile), findsOneWidget);
    expect(find.text(l10n.windowsSetupOpenFailed), findsNothing);
    expect(find.textContaining('app.so'), findsOneWidget);
    expect(find.text(l10n.commonRetry), findsOneWidget);
    expect(started, isEmpty);
  });

  testWidgets('a copy whose version cannot be read is not named as one', (
    tester,
  ) async {
    await show(
      tester,
      controller(
        installed: InstalledCopy(directory: copy.directory, version: null),
      ),
    );
    expect(find.text(l10n.windowsSetupUpdateTitle), findsOneWidget);
    expect(
      find.text(l10n.windowsSetupUpdateBodyUnknownVersion),
      findsOneWidget,
    );
  });

  testWidgets('an installed copy that would not start is offered Reinstall', (
    tester,
  ) async {
    // Only a copy of this version or newer is checked, so the repair puts
    // the same version back, or an older one: never "Update".
    await show(
      tester,
      controller(
        installed: copy,
        version: '0.19.0-dev.100',
        willNotStart: 'blocked by policy',
      ),
    );
    expect(find.text(l10n.windowsSetupRepairTitle), findsOneWidget);
    expect(find.text(l10n.windowsSetupRepairBody), findsOneWidget);
    expect(find.text('blocked by policy'), findsOneWidget);
    expect(find.text(l10n.windowsSetupReinstall), findsOneWidget);
    expect(find.text(l10n.windowsSetupUpdate), findsNothing);
    expect(find.text(l10n.windowsSetupJustRun), findsOneWidget);

    // Nor while it runs.
    holdSetup = Completer<void>();
    await tester.tap(find.text(l10n.windowsSetupReinstall));
    await tester.pump();
    expect(find.text(l10n.windowsSetupInstalling), findsOneWidget);
    expect(find.text(l10n.windowsSetupUpdating), findsNothing);
    holdSetup!.complete();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  });

  testWidgets('Install shows it running, then Open starts the copy', (
    tester,
  ) async {
    holdSetup = Completer<void>();
    await show(tester, controller());
    await tester.tap(find.text(l10n.windowsSetupInstall));
    await tester.pump();
    expect(find.text(l10n.windowsSetupInstalling), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    // Nothing to press while the setup runs: it cannot be stopped from here,
    // and the title bar's X waits for it - unless pressed again
    // ([WindowsSetupController.cancel]).
    expect(find.bySubtype<ButtonStyleButton>(), findsNothing);

    holdSetup!.complete();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text(l10n.windowsSetupReadyTitle), findsOneWidget);
    expect(find.text(l10n.windowsSetupReadyBody), findsOneWidget);

    await tapUntil(tester, l10n.windowsSetupOpen, () => quits == 1);
    expect(started, [copy.executable]);
  });

  testWidgets('a failure shows the code and the log, and Retry runs again', (
    tester,
  ) async {
    exitCode = 5;
    await tester.runAsync(
      () => File(
        '${dir.path}${Platform.pathSeparator}${WindowsSetupController.logName}',
      ).writeAsString('Aborted: no space left'),
    );
    final c = controller();
    await show(tester, c);
    await tapUntil(
      tester,
      l10n.windowsSetupInstall,
      () => c.step == SetupStep.failed,
    );
    expect(find.text(l10n.windowsSetupFailedTitle), findsOneWidget);
    expect(find.text(l10n.windowsSetupFailedCode(5)), findsOneWidget);
    expect(find.text('Aborted: no space left'), findsOneWidget);

    exitCode = 0;
    await tapUntil(tester, l10n.commonRetry, () => c.step == SetupStep.ready);
    expect(find.text(l10n.windowsSetupReadyTitle), findsOneWidget);
  });

  testWidgets('a setup that leaves no copy says so, over its log', (
    tester,
  ) async {
    afterInstall = null;
    await tester.runAsync(
      () => File(
        '${dir.path}${Platform.pathSeparator}${WindowsSetupController.logName}',
      ).writeAsString('Setup finished.'),
    );
    final c = controller();
    await show(tester, c);
    await tapUntil(
      tester,
      l10n.windowsSetupInstall,
      () => c.step == SetupStep.failed,
    );
    expect(find.text(l10n.windowsSetupFailedNoCopy), findsOneWidget);
    expect(find.text('Setup finished.'), findsOneWidget);
  });

  testWidgets('a setup that did not run says why, not an old log', (
    tester,
  ) async {
    runError = const ProcessException('setup.exe', [], 'blocked by policy', 5);
    await tester.runAsync(
      () => File(
        '${dir.path}${Platform.pathSeparator}${WindowsSetupController.logName}',
      ).writeAsString('an earlier run'),
    );
    final c = controller();
    await show(tester, c);
    await tapUntil(
      tester,
      l10n.windowsSetupInstall,
      () => c.step == SetupStep.failed,
    );
    expect(find.text(l10n.windowsSetupFailedBody), findsOneWidget);
    expect(find.textContaining('blocked by policy'), findsOneWidget);
    expect(find.text('an earlier run'), findsNothing);
  });

  testWidgets('an installed copy that will not open says so', (tester) async {
    openError = const ProcessException('qunleashed.exe', [], 'gone', 2);
    final c = controller();
    await show(tester, c);
    await tapUntil(
      tester,
      l10n.windowsSetupInstall,
      () => c.step == SetupStep.ready,
    );
    await tapUntil(tester, l10n.windowsSetupOpen, () => c.error != null);
    expect(find.text(l10n.windowsSetupReadyTitle), findsOneWidget);
    expect(find.text(l10n.windowsSetupOpenFailed), findsOneWidget);
    expect(find.textContaining('gone'), findsOneWidget);
    expect(quits, 0);

    openError = null;
    await tapUntil(tester, l10n.windowsSetupOpen, () => quits == 1);
    expect(started, [copy.executable]);
  });

  testWidgets('Just run hands over to the app', (tester) async {
    await show(tester, controller());
    await tapUntil(tester, l10n.windowsSetupJustRun, () => justRuns == 1);
    expect(quits, 0);
  });

  testWidgets('Cancel closes the window', (tester) async {
    await show(tester, controller());
    await tapUntil(tester, l10n.commonCancel, () => quits == 1);
  });

  group('the uninstall window', () {
    const installed = r'C:\Programs\qUnleashed\unins000.exe';
    late List<List<String>> uninstalls;
    late Object? startError;

    setUp(() {
      uninstalls = [];
      startError = null;
    });

    WindowsUninstallController uninstall({
      String? uninstaller,
      Future<List<String>> Function()? data,
    }) => WindowsUninstallController(
      uninstaller: uninstaller,
      quit: () async => quits++,
      dataToDelete: data ?? () async => [r'C:\data'],
      workDirectory: () async => dir,
      processId: 1,
      start: (executable, args) async {
        final error = startError;
        if (error != null) throw error;
        uninstalls.add(args);
      },
    );

    Future<void> showUninstall(
      WidgetTester tester,
      WindowsUninstallController c,
    ) async {
      sizeView(tester, setupWindowSize);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
          home: WindowsUninstallPage(
            controller: c,
            version: '0.19.0-dev · 100',
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('asks first, and keeps the data unless told otherwise', (
      tester,
    ) async {
      final c = uninstall(uninstaller: installed);
      await showUninstall(tester, c);
      expect(find.text('0.19.0-dev · 100'), findsOneWidget);
      expect(find.text(l10n.windowsUninstallTitle), findsOneWidget);
      expect(find.text(l10n.windowsUninstallBody), findsOneWidget);
      expect(find.text(l10n.windowsUninstallKeepsFiles), findsOneWidget);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);

      // The label ticks the box as well as the box itself.
      await tester.tap(find.text(l10n.windowsUninstallDeleteData));
      await tester.pump();
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      expect(c.deleteData, isFalse);
      await tester.tap(find.byType(Checkbox));
      await tester.pump();

      await tapUntil(tester, l10n.windowsUninstall, () => quits == 1);
      expect(uninstalls.single.last, startsWith('/DELETEDATA='));
    });

    testWidgets('takes no answer while the uninstall is being prepared', (
      tester,
    ) async {
      final listing = Completer<List<String>>();
      final c = uninstall(uninstaller: installed, data: () => listing.future)
        ..deleteData = true;
      await showUninstall(tester, c);
      await tester.runAsync(() async {
        unawaited(c.uninstall());
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(c.busy, isTrue);
      final button = find.widgetWithText(FilledButton, l10n.windowsUninstall);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).onChanged, isNull);
      await tester.tap(find.text(l10n.windowsUninstallDeleteData));
      await tester.pump();
      expect(c.deleteData, isTrue);
      await tester.runAsync(() async {
        listing.complete([r'C:\data']);
        while (quits == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      expect(uninstalls.single.last, startsWith('/DELETEDATA='));
    });

    testWidgets('with nothing installed, only closes', (tester) async {
      await showUninstall(tester, uninstall());
      expect(find.text(l10n.windowsUninstallNotInstalledTitle), findsOneWidget);
      expect(find.text(l10n.windowsUninstallNotInstalledBody), findsOneWidget);
      expect(find.bySubtype<ButtonStyleButton>(), findsOneWidget);
      await tapUntil(tester, l10n.commonClose, () => quits == 1);
    });

    testWidgets('an uninstaller that will not start says why, and Retry', (
      tester,
    ) async {
      startError = const ProcessException('unins000.exe', [], 'not found', 2);
      final c = uninstall(uninstaller: installed);
      await showUninstall(tester, c);
      await tapUntil(
        tester,
        l10n.windowsUninstall,
        () => c.step == UninstallStep.failed,
      );
      expect(find.text(l10n.windowsUninstallFailedTitle), findsOneWidget);
      expect(find.textContaining('not found'), findsOneWidget);
      // The choice is there to change before Retry.
      await tester.tap(find.text(l10n.windowsUninstallDeleteData));
      await tester.pump();
      expect(c.deleteData, isTrue);

      startError = null;
      await tapUntil(tester, l10n.commonRetry, () => quits == 1);
      expect(uninstalls.single.last, startsWith('/DELETEDATA='));
    });
  });
}
