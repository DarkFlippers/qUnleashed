// The App updates screen, the rail badge and the prompt it opens: what each
// shows for the state the controller is in, and that their taps reach it.
//
// The controller is started under `runAsync`, so its six-hour timer belongs to
// the real zone and not to the test's fake clock, which would otherwise fail
// the test for a timer still pending at its end.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/nav_bar.dart';
import 'package:qunleashed/app/update_badge.dart';
import 'package:qunleashed/pages/option/app_update_scope.dart';
import 'package:qunleashed/pages/option/page.dart';
import 'package:qunleashed/pages/option/pages/app_updates.dart';
import 'package:qunleashed/services/app_update/controller.dart';
import 'package:qunleashed/services/app_update/release_feed.dart';
import 'package:qunleashed/services/app_update/settings.dart';
import 'package:qunleashed/services/app_update/windows_installer.dart';
import 'package:qunleashed/services/build_identity.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_update_fakes.dart';
import 'view_size.dart';

/// Where the release-page links lead for a release on the dev track, which is
/// what these tests offer. Tests run as Android, where a link opened with
/// `inApp: false` is offered as a menu naming it.
const _releasePage =
    'https://github.com/DarkFlippers/qUnleashed/releases/tag/dev';

void main() {
  late FakeReleaseServer server;
  late FakeInstaller installer;

  late FlipperActivity activity;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    server = FakeReleaseServer();
    installer = FakeInstaller();
    activity = FlipperActivity();
  });

  AppUpdateController unstarted({bool platform = true}) {
    final c = AppUpdateController(
      activity: activity,
      readStamp: () async => fakeStamp('0.18.2', '109000', BuildChannel.dev),
      feed: ReleaseFeed(fetchText: server.fetch),
      settings: AppUpdateSettings(),
      installer: installer,
      platformSupported: platform,
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<AppUpdateController> started(
    WidgetTester tester, {
    bool platform = true,
  }) async {
    final c = unstarted(platform: platform);
    await tester.runAsync(c.start);
    return c;
  }

  Future<void> show(
    WidgetTester tester,
    AppUpdateController c,
    Widget child,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
        // Above the Navigator, as `QUnleashedApp` mounts it, so a pushed
        // route is inside the scope too.
        builder: (context, navigator) =>
            AppUpdateScope(notifier: c, child: navigator!),
        home: Scaffold(body: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  final l10n = l10nGlobal;

  /// Keeps [work] running on the app's activity until the test ends.
  void busyWith(FlipperWork work) {
    final hold = Completer<void>();
    // Let go of, not waited for, when the test ends: it started on the
    // test's fake clock, which has stopped by then.
    activity.run(work, () => hold.future).ignore();
    addTearDown(hold.complete);
  }

  group('the screen', () {
    testWidgets('an installed copy offers the update and runs it', (
      tester,
    ) async {
      final c = await started(tester);
      await show(tester, c, const AppUpdatesSettingsPage());

      expect(
        find.text(l10n.appUpdateInstalledVersion('0.18.2-dev · 109000')),
        findsOneWidget,
      );
      expect(
        find.text(l10n.appUpdateAvailable('0.18.2-dev · 109780')),
        findsOneWidget,
      );
      expect(find.text(l10n.appUpdatePortableNote), findsNothing);

      await tester.runAsync(() async {
        await tester.tap(find.text(l10n.appUpdateInstall));
        await pumpEventQueue();
      });
      await tester.pump();
      expect(installer.runs, hasLength(1));
      expect(find.text(l10n.appUpdateInstalling), findsOneWidget);
      expect(find.text(l10n.appUpdateInstall), findsNothing);
    });

    group('while the app is busy with the Flipper', () {
      // Updating closes the app, and what it is doing ends with it (#549).
      testWidgets('Update asks first, naming what it would stop', (
        tester,
      ) async {
        busyWith(FlipperWork.keyRecovery);
        busyWith(FlipperWork.appInstall);
        busyWith(FlipperWork.firmwareUpdate);
        busyWith(FlipperWork.fileTransfer);
        final c = await started(tester);
        await show(tester, c, const AppUpdatesSettingsPage());

        await tester.tap(find.text(l10n.appUpdateInstall));
        await tester.pumpAndSettle();
        expect(find.text(l10n.appUpdateStopsTitle), findsOneWidget);
        expect(
          find.text(
            '${l10n.appUpdateStopsBody}\n'
            '•  ${l10n.appUpdateStopsFileTransfer}\n'
            '•  ${l10n.appUpdateStopsFirmwareUpdate}\n'
            '•  ${l10n.appUpdateStopsAppInstall}\n'
            '•  ${l10n.appUpdateStopsKeyRecovery}',
          ),
          findsOneWidget,
        );
        expect(installer.runs, isEmpty);
      });

      testWidgets('Cancel updates nothing', (tester) async {
        busyWith(FlipperWork.firmwareUpdate);
        final c = await started(tester);
        await show(tester, c, const AppUpdatesSettingsPage());

        await tester.tap(find.text(l10n.appUpdateInstall));
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.commonCancel));
        await tester.pumpAndSettle();
        expect(find.text(l10n.appUpdateStopsTitle), findsNothing);
        expect(installer.runs, isEmpty);
        expect(c.status, AppUpdateStatus.available);
      });

      testWidgets('Update anyway updates', (tester) async {
        busyWith(FlipperWork.appInstall);
        final c = await started(tester);
        await show(tester, c, const AppUpdatesSettingsPage());

        await tester.tap(find.text(l10n.appUpdateInstall));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(find.text(l10n.appUpdateStopsConfirm));
          await pumpEventQueue();
        });
        await tester.pump();
        expect(installer.runs, hasLength(1));
      });
    });

    testWidgets('a portable copy is sent to the release page instead', (
      tester,
    ) async {
      installer.installed = false;
      final c = await started(tester);
      await show(tester, c, const AppUpdatesSettingsPage());

      expect(find.text(l10n.appUpdateInstall), findsNothing);
      expect(find.text(l10n.appUpdateOpenReleasePage), findsOneWidget);
      expect(find.text(l10n.appUpdatePortableNote), findsOneWidget);
    });

    testWidgets('picking a channel switches to it', (tester) async {
      final c = await started(tester);
      await show(tester, c, const AppUpdatesSettingsPage());
      expect(c.channel, AppUpdateChannel.dev);

      await tester.runAsync(() async {
        await tester.tap(find.text(l10n.appUpdateChannelStable));
        await pumpEventQueue();
      });
      await tester.pump();
      expect(c.channel, AppUpdateChannel.stable);
      // 0.18.1 is the release, older than this dev build of 0.18.2.
      expect(find.text(l10n.appUpdateUpToDate), findsOneWidget);
    });

    testWidgets('checking is not offered while an install runs', (
      tester,
    ) async {
      installer.gate = Completer<void>();
      final c = await started(tester);
      await show(tester, c, const AppUpdatesSettingsPage());

      await tester.runAsync(() async {
        await tester.tap(find.text(l10n.appUpdateInstall));
        await pumpEventQueue();
      });
      await tester.pump();
      expect(c.busy, isTrue);
      final check = tester.widget<OutlinedButton>(
        find.ancestor(
          of: find.text(l10n.appUpdateCheckNow),
          matching: find.byType(OutlinedButton),
        ),
      );
      expect(check.onPressed, isNull);
      installer.gate!.complete();
    });
  });

  group('the Settings tile', () {
    // Tall enough that the tile, the last of the list, is laid out: off
    // screen, `find.text` would miss it, and "no tile" would pass for that.
    const tall = Size(900, 2400);
    final ready = l10n.settingsAppUpdatesAvailable('0.18.2-dev · 109780');

    testWidgets('is not there where the app does not update itself', (
      tester,
    ) async {
      sizeView(tester, tall);
      // No update on offer on either side, so only `supported` differs: a
      // tile shown only with an update on offer would fail here.
      server.dev = fakeSums('0.18.2-dev.109000');
      final c = await started(tester);
      await show(tester, c, const SettingsPage());
      expect(find.text(l10n.settingsAppUpdatesTitle), findsOneWidget);
      expect(find.text(l10n.settingsAppUpdatesSubtitle), findsOneWidget);

      final off = await started(tester, platform: false);
      await show(tester, off, const SettingsPage());
      expect(find.text(l10n.settingsAppUpdatesTitle), findsNothing);
    });

    testWidgets('keeps naming the update after a failed install or check', (
      tester,
    ) async {
      sizeView(tester, tall);
      installer.failure = UpdateIntegrityException('x.exe', 'a', 'b');
      final c = await started(tester);
      await tester.runAsync(c.install);
      expect(c.status, AppUpdateStatus.installFailed);
      await show(tester, c, const SettingsPage());
      expect(find.text(ready), findsOneWidget);

      server.error = StateError('offline');
      await tester.runAsync(c.checkNow);
      expect(c.status, AppUpdateStatus.checkFailed);
      await tester.pump();
      expect(find.text(ready), findsOneWidget);
    });
  });

  group('the rail badge', () {
    testWidgets('is drawn only while a newer build waits', (tester) async {
      server.dev = fakeSums('0.18.2-dev.109000');
      final c = await started(tester);
      await show(tester, c, const AppUpdateRailBadge());
      // The whole button, not only its icon: while busy it draws a ring
      // instead, and that must not show while up to date either.
      expect(find.byType(FlipperRailButton), findsNothing);

      server.dev = fakeSums('0.18.2-dev.109780');
      await tester.runAsync(c.checkNow);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.system_update_alt_rounded), findsOneWidget);
      // Nothing opens by itself, here after a check the user asked for: the
      // prompt waits for the badge to be pressed.
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        find.byTooltip(l10n.appUpdateRailTooltip('0.18.2-dev · 109780')),
        findsOneWidget,
      );
      // Filled, not tinted: a tint is what a selected destination looks like.
      // The icon is drawn on the fill, so in the colour made for it.
      final fill = tester.widget<Material>(
        find
            .ancestor(
              of: find.byIcon(Icons.system_update_alt_rounded),
              matching: find.byType(Material),
            )
            .first,
      );
      final colors = tester.element(find.byType(AppUpdateRailBadge)).appColors;
      expect(fill.color, colors.accent);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.system_update_alt_rounded)).color,
        colors.onAccent,
      );
    });

    testWidgets('opens nothing when a background check finds an update', (
      tester,
    ) async {
      final c = unstarted();
      await show(tester, c, const AppUpdateRailBadge());
      expect(find.byType(FlipperRailButton), findsNothing);
      // The check at start is a quiet one, the kind that runs unattended.
      await tester.runAsync(c.start);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.system_update_alt_rounded), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('while the update installs, is its progress', (tester) async {
      final semantics = tester.ensureSemantics();
      installer.gate = Completer<void>();
      final c = await started(tester);
      await show(tester, c, const AppUpdateRailBadge());

      unawaited(c.install());
      await tester.pump();
      expect(find.byIcon(Icons.system_update_alt_rounded), findsNothing);
      CircularProgressIndicator ring() =>
          tester.widget(find.byType(CircularProgressIndicator));
      final colors = tester.element(find.byType(AppUpdateRailBadge)).appColors;
      expect(ring().value, 1.0);
      expect(ring().color, colors.onAccent);
      expect(find.byTooltip(l10n.appUpdateDownloadingPercent(100)), findsOne);
      // The label says the percentage already; the ring does not say it again.
      expect(
        tester.getSemantics(find.byType(InkWell)),
        isSemantics(
          label: l10n.appUpdateDownloadingPercent(100),
          value: '',
          isButton: true,
          hasTapAction: true,
        ),
      );
      // The tooltip says what the label says, and is left out rather than
      // read a second time from a node above.
      expect(
        find.semantics.byPredicate((node) => node.tooltip.isNotEmpty),
        findsNothing,
      );

      // Nothing on screen is animating, so the first pump only runs the
      // install on to its launch, which asks for a frame; the second draws it.
      installer.gate!.complete();
      await tester.pump();
      await tester.pump();
      expect(c.status, AppUpdateStatus.installing);
      expect(find.byTooltip(l10n.appUpdateInstalling), findsOneWidget);
      expect(ring().value, isNull);
      semantics.dispose();
    });
  });

  group('the prompt the badge opens', () {
    Future<AppUpdateController> openPrompt(WidgetTester tester) async {
      final c = await started(tester);
      await show(tester, c, const AppUpdateRailBadge());
      await tester.tap(find.byIcon(Icons.system_update_alt_rounded));
      await tester.pumpAndSettle();
      // The type the tests that say no prompt opened look for.
      expect(find.byType(AlertDialog), findsOneWidget);
      return c;
    }

    final title = l10n.appUpdateRailTooltip('0.18.2-dev · 109780');

    FilledButton install(WidgetTester tester) => tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, l10n.appUpdateInstall),
    );

    testWidgets('names the update and installs it, showing how it goes', (
      tester,
    ) async {
      installer.gate = Completer<void>();
      await openPrompt(tester);
      double? bar() => tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value;
      expect(find.text(title), findsOneWidget);
      expect(
        find.text(l10n.appUpdateInstalledVersion('0.18.2-dev · 109000')),
        findsOneWidget,
      );
      // The title says it is available; the body does not say it twice. And
      // with nothing failed, the release page is not offered beside Update.
      expect(
        find.text(l10n.appUpdateAvailable('0.18.2-dev · 109780')),
        findsNothing,
      );
      expect(find.text(l10n.appUpdateOpenReleasePage), findsNothing);

      await tester.tap(find.text(l10n.appUpdateInstall));
      await tester.pump();
      expect(installer.runs, hasLength(1));
      // Still open, still naming the release while the controller, busy,
      // offers nothing - and the button pressed stays, disabled.
      expect(find.text(title), findsOneWidget);
      expect(find.text(l10n.appUpdateDownloadingPercent(100)), findsOne);
      expect(bar(), 1.0);
      expect(install(tester).onPressed, isNull);

      // The tap's ink and the button's fade to disabled are still running, so
      // the first pump draws as well; the second is there so that this does
      // not depend on them.
      installer.gate!.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text(l10n.appUpdateInstalling), findsOneWidget);
      expect(bar(), isNull);
      expect(install(tester).onPressed, isNull);
    });

    testWidgets('closing it cancels nothing, and reopened it names the '
        'release still installing', (tester) async {
      installer.gate = Completer<void>();
      final c = await openPrompt(tester);
      await tester.tap(find.text(l10n.appUpdateInstall));
      await tester.pump();

      await tester.tap(find.text(l10n.appUpdatePromptLater));
      await tester.pumpAndSettle();
      expect(find.text(title), findsNothing);
      expect(c.status, AppUpdateStatus.downloading);

      // The badge is the download's ring now, and opens the prompt as well.
      await tester.tap(find.byType(CircularProgressIndicator));
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(install(tester).onPressed, isNull);

      // Closed again, the install still goes on to launch, and only once.
      await tester.tap(find.text(l10n.appUpdatePromptLater));
      await tester.pumpAndSettle();
      installer.gate!.complete();
      await tester.pump();
      await tester.pump();
      expect(c.status, AppUpdateStatus.installing);
      expect(installer.runs, hasLength(1));
    });

    testWidgets('a release gone mid-download gives way to the one that '
        'replaced it', (tester) async {
      server.dev = fakeSums('0.18.2-dev.109780');
      final c = await openPrompt(tester);
      // The dev release is replaced on every push: the download is a 404,
      // and the check after it finds the build that replaced it.
      installer.failure = ReleaseGoneException(ReleaseTrack.dev, 'gone');
      server.dev = fakeSums('0.18.2-dev.109790');
      // The fake server answers without a timer, so settling runs the
      // download, the 404 and the check after it to the end.
      await tester.tap(find.text(l10n.appUpdateInstall));
      await tester.pumpAndSettle();

      expect(c.offer!.version.label, '0.18.2-dev · 109790');
      expect(find.text(title), findsNothing);
      expect(
        find.text(l10n.appUpdateRailTooltip('0.18.2-dev · 109790')),
        findsOneWidget,
      );
      expect(install(tester).onPressed, isNotNull);
    });

    // The 404 sends it to check again. Whether that finds no dev release at
    // all for the moment, one with nothing newer, or fails, the release that
    // went away must not stay on offer, or Update would only 404 again.
    for (final (situation, arrange, status, says) in [
      (
        'nothing replaces it yet',
        () => server.dev = null,
        AppUpdateStatus.incomplete,
        l10n.appUpdateIncomplete,
      ),
      (
        'what replaces it is not newer',
        () => server.dev = fakeSums('0.18.2-dev.109000'),
        AppUpdateStatus.upToDate,
        l10n.appUpdateUpToDate,
      ),
      (
        'the check after it fails',
        () => server.error = StateError('offline'),
        AppUpdateStatus.checkFailed,
        l10n.appUpdateCheckFailed,
      ),
    ]) {
      testWidgets('a release gone, when $situation, stops being named', (
        tester,
      ) async {
        final c = await openPrompt(tester);
        installer.failure = ReleaseGoneException(ReleaseTrack.dev, 'gone');
        arrange();
        // The fake server answers without a timer, so settling runs the
        // download, the 404 and the check after it to the end.
        await tester.tap(find.text(l10n.appUpdateInstall));
        await tester.pumpAndSettle();

        expect(c.status, status);
        expect(c.offer, isNull);
        expect(find.text(title), findsNothing);
        expect(find.text(l10n.settingsAppUpdatesTitle), findsOneWidget);
        expect(find.text(says), findsOneWidget);
        expect(find.byType(FilledButton), findsNothing);
        expect(find.text(l10n.commonClose), findsOneWidget);
        expect(find.text(l10n.appUpdatePromptLater), findsNothing);
      });
    }

    testWidgets('a failed install says so, can be tried again, and links the '
        'release page', (tester) async {
      installer.failure = StateError('no setup');
      await openPrompt(tester);

      await tester.tap(find.text(l10n.appUpdateInstall));
      await tester.pumpAndSettle();
      final failed = tester.widget<Text>(
        find.text(l10n.appUpdateInstallFailed),
      );
      final colors = tester.element(find.text(title)).appColors;
      expect(failed.style!.color, colors.danger);
      expect(find.text(title), findsOneWidget);
      expect(install(tester).onPressed, isNotNull);
      // What the failure says to do, one tap away.
      await tester.tap(
        find.widgetWithText(TextButton, l10n.appUpdateOpenReleasePage),
      );
      await tester.pumpAndSettle();
      expect(find.text(title), findsNothing);
      expect(find.text(_releasePage), findsOneWidget);
    });

    testWidgets('opens from a screen reader too', (tester) async {
      final semantics = tester.ensureSemantics();
      final c = await started(tester);
      // Inside a labelled group: the badge's node is its own, and is not
      // merged into the group's.
      await show(
        tester,
        c,
        Semantics(label: 'rail', child: const AppUpdateRailBadge()),
      );
      // One node, which a keyboard user's focus lands on as well.
      expect(
        tester.getSemantics(find.byType(InkWell)),
        isSemantics(
          label: title,
          isButton: true,
          hasTapAction: true,
          isFocusable: true,
        ),
      );
      // The tooltip says what the label says, and is left out rather than
      // read a second time from a node above.
      expect(
        find.semantics.byPredicate((node) => node.tooltip.isNotEmpty),
        findsNothing,
      );
      tester.semantics.tap(find.semantics.byLabel(title));
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('sends a portable copy to the release page', (tester) async {
      installer.installed = false;
      await openPrompt(tester);
      expect(find.text(l10n.appUpdateInstall), findsNothing);
      expect(find.text(l10n.appUpdatePortableNote), findsOneWidget);

      // The address shows without a launcher mock: see [_releasePage].
      await tester.tap(find.text(l10n.appUpdateOpenReleasePage));
      await tester.pumpAndSettle();
      expect(find.text(title), findsNothing);
      expect(find.text(_releasePage), findsOneWidget);
    });

    testWidgets('Settings opens the App updates screen in its place', (
      tester,
    ) async {
      await openPrompt(tester);
      await tester.tap(find.text(l10n.appUpdatePromptSettings));
      await tester.pumpAndSettle();
      // Gone, not hidden under the page: back from Settings is not back to
      // the prompt.
      expect(find.text(title, skipOffstage: false), findsNothing);
      expect(find.byType(AppUpdatesSettingsPage), findsOneWidget);
      expect(find.text(l10n.appUpdateChannelGroup), findsOneWidget);
    });

    testWidgets('asks first while the app is busy with the Flipper, and '
        'stays open when told not to', (tester) async {
      await openPrompt(tester);
      busyWith(FlipperWork.appInstall);

      await tester.tap(find.text(l10n.appUpdateInstall));
      await tester.pumpAndSettle();
      expect(find.text(l10n.appUpdateStopsTitle), findsOneWidget);
      expect(
        find.textContaining(l10n.appUpdateStopsAppInstall),
        findsOneWidget,
      );
      await tester.tap(find.text(l10n.commonCancel));
      await tester.pumpAndSettle();
      expect(installer.runs, isEmpty);
      expect(find.text(title), findsOneWidget);
    });

    testWidgets('Later closes it, and the badge stays', (tester) async {
      await openPrompt(tester);
      await tester.tap(find.text(l10n.appUpdatePromptLater));
      await tester.pumpAndSettle();
      expect(find.text(title, skipOffstage: false), findsNothing);
      expect(find.byIcon(Icons.system_update_alt_rounded), findsOneWidget);
      expect(installer.runs, isEmpty);
    });
  });
}
