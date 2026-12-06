// The App updates screen and the rail badge: what each shows for the state
// the controller is in, and that their taps reach it.
//
// The controller is started under `runAsync`, so its six-hour timer belongs to
// the real zone and not to the test's fake clock, which would otherwise fail
// the test for a timer still pending at its end.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/app/update_badge.dart';
import 'package:qunleashed/pages/option/app_update_scope.dart';
import 'package:qunleashed/pages/option/page.dart';
import 'package:qunleashed/pages/option/pages/app_updates.dart';
import 'package:qunleashed/services/app_update/controller.dart';
import 'package:qunleashed/services/app_update/release_feed.dart';
import 'package:qunleashed/services/app_update/settings.dart';
import 'package:qunleashed/services/app_update/windows_installer.dart';
import 'package:qunleashed/services/build_identity.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_update_fakes.dart';
import 'view_size.dart';

void main() {
  late FakeReleaseServer server;
  late FakeInstaller installer;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    server = FakeReleaseServer();
    installer = FakeInstaller();
  });

  Future<AppUpdateController> started(
    WidgetTester tester, {
    bool platform = true,
  }) async {
    final c = AppUpdateController(
      readStamp: () async => fakeStamp('0.18.2', '109000', BuildChannel.dev),
      feed: ReleaseFeed(fetchText: server.fetch),
      settings: AppUpdateSettings(),
      installer: installer,
      platformSupported: platform,
    );
    addTearDown(c.dispose);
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

    testWidgets(
      'an installed copy offered a release with no setup is told so',
      (tester) async {
        server.dev = fakeSums('0.18.2-dev.109780', setup: false);
        final c = await started(tester);
        await show(tester, c, const AppUpdatesSettingsPage());

        expect(find.text(l10n.appUpdateInstall), findsNothing);
        expect(find.text(l10n.appUpdateNoInstallerNote), findsOneWidget);
        expect(find.text(l10n.appUpdatePortableNote), findsNothing);
      },
    );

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

    testWidgets('keeps naming the update after a failed install', (
      tester,
    ) async {
      sizeView(tester, tall);
      installer.failure = UpdateIntegrityException('x.exe', 'a', 'b');
      final c = await started(tester);
      await tester.runAsync(c.install);
      expect(c.status, AppUpdateStatus.installFailed);
      await show(tester, c, const SettingsPage());
      expect(find.text(ready), findsOneWidget);
    });

    testWidgets('keeps naming the update after a failed check', (tester) async {
      sizeView(tester, tall);
      final c = await started(tester);
      server.error = StateError('offline');
      await tester.runAsync(c.checkNow);
      expect(c.status, AppUpdateStatus.checkFailed);
      await show(tester, c, const SettingsPage());
      expect(find.text(ready), findsOneWidget);
    });
  });

  group('the rail badge', () {
    testWidgets('is drawn only while a newer build waits', (tester) async {
      server.dev = fakeSums('0.18.2-dev.109000');
      final c = await started(tester);
      await show(tester, c, const AppUpdateRailBadge());
      expect(find.byIcon(Icons.system_update_alt_rounded), findsNothing);

      server.dev = fakeSums('0.18.2-dev.109780');
      await tester.runAsync(c.checkNow);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.system_update_alt_rounded), findsOneWidget);
      expect(
        find.byTooltip(l10n.appUpdateRailTooltip('0.18.2-dev · 109780')),
        findsOneWidget,
      );
    });

    testWidgets('opens the App updates screen, with the update on it', (
      tester,
    ) async {
      final c = await started(tester);
      await show(tester, c, const AppUpdateRailBadge());

      await tester.tap(find.byIcon(Icons.system_update_alt_rounded));
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.appUpdateAvailable('0.18.2-dev · 109780')),
        findsOneWidget,
      );
      expect(find.text(l10n.appUpdateInstall), findsOneWidget);
    });
  });
}
