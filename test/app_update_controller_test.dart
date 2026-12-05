import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/app_update/app_version.dart';
import 'package:qunleashed/services/app_update/controller.dart';
import 'package:qunleashed/services/app_update/release_feed.dart';
import 'package:qunleashed/services/app_update/settings.dart';
import 'package:qunleashed/services/app_update/windows_installer.dart';
import 'package:qunleashed/services/build_identity.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_update_fakes.dart';
import 'kept_lines.dart';

void main() {
  late FakeReleaseServer feed;
  late FakeInstaller installer;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    feed = FakeReleaseServer();
    installer = FakeInstaller();
  });

  AppUpdateController controller({
    BuildStamp? stamp,
    bool platform = true,
    Duration interval = const Duration(hours: 6),
  }) {
    final c = AppUpdateController(
      readStamp: () async =>
          stamp ?? fakeStamp('0.18.2', '109000', BuildChannel.dev),
      feed: ReleaseFeed(fetchText: feed.fetch),
      settings: AppUpdateSettings(),
      installer: installer,
      platformSupported: platform,
      interval: interval,
    );
    addTearDown(c.dispose);
    return c;
  }

  group('whether it applies', () {
    test('off another platform it never reads the feed', () async {
      final c = controller(platform: false);
      await c.start();
      expect(c.supported, isFalse);
      expect(feed.asked, isEmpty);
    });

    test(
      'a local build has nothing to compare and never reads the feed',
      () async {
        final c = controller(
          stamp: fakeStamp('0.18.2', '1', BuildChannel.local),
        );
        await c.start();
        expect(c.supported, isFalse);
        expect(feed.asked, isEmpty);
      },
    );
  });

  group('the channel', () {
    test('follows a dev build when nothing is stored', () async {
      final c = controller();
      await c.start();
      expect(c.channel, AppUpdateChannel.dev);
    });

    test('follows a release when nothing is stored', () async {
      final c = controller(
        stamp: fakeStamp('0.18.1', '109000', BuildChannel.release),
      );
      await c.start();
      expect(c.channel, AppUpdateChannel.stable);
      // Stable reads the release alone.
      expect(feed.asked, [ReleaseFeed.manifestUrl(ReleaseTrack.stable)]);
    });

    test('a stored choice wins over the build', () async {
      SharedPreferences.setMockInitialValues({'app_update.channel': 'stable'});
      final c = controller();
      await c.start();
      expect(c.channel, AppUpdateChannel.stable);
    });

    test('switching remembers the choice and checks the new channel', () async {
      final c = controller(
        stamp: fakeStamp('0.18.1', '109000', BuildChannel.release),
      );
      await c.start();
      expect(c.status, AppUpdateStatus.upToDate);
      await c.setChannel(AppUpdateChannel.dev);
      expect(c.status, AppUpdateStatus.available);
      expect(c.latest!.version, AppVersion.tryParse('0.18.2-dev.109780'));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('app_update.channel'), 'dev');
    });

    test('an answer for the channel the user just left is dropped', () async {
      final c = controller(
        stamp: fakeStamp('0.18.1', '109000', BuildChannel.release),
      );
      feed.gate = Completer<void>();
      final first = c.start();
      await pumpEventQueue();
      // The Stable check is still waiting when the user picks Development.
      final switched = c.setChannel(AppUpdateChannel.dev);
      feed.gate!.complete();
      feed.gate = null;
      await Future.wait([first, switched]);
      expect(c.channel, AppUpdateChannel.dev);
      expect(c.status, AppUpdateStatus.available);
      expect(c.latest!.track, ReleaseTrack.dev);
    });
  });

  group('checking', () {
    test('a newer build is offered, and only a newer one', () async {
      final c = controller();
      await c.start();
      expect(c.status, AppUpdateStatus.available);
      expect(c.latest!.version, AppVersion.tryParse('0.18.2-dev.109780'));

      feed.dev = fakeSums('0.18.2-dev.109000');
      await c.checkNow();
      expect(c.status, AppUpdateStatus.upToDate);
      expect(c.latest, isNull);
    });

    test(
      'a release of the version being built toward outranks its dev builds',
      () async {
        feed.stable = fakeSums('0.18.2');
        final c = controller(
          stamp: fakeStamp('0.18.2', '109780', BuildChannel.dev),
        );
        await c.start();
        expect(c.latest!.track, ReleaseTrack.stable);
        expect(c.latest!.version, const AppVersion(0, 18, 2));
      },
    );

    test(
      'a check the user asked for that fails says so, and logs it',
      () async {
        recordKeptLines();
        feed.error = AppHttpException(503, 'x');
        final c = controller();
        await c.start();
        expect(c.status, AppUpdateStatus.checkFailed);
        final lines = keptAbout('[AppUpdate] checking the dev channel failed');
        expect(lines, hasLength(1));
        expect(keptLevelOf(lines.single), KeptLevel.caught);
      },
    );

    test(
      'a background check that fails keeps the newer build already found',
      () async {
        final c = controller(interval: const Duration(milliseconds: 1));
        await c.start();
        expect(c.status, AppUpdateStatus.available);

        feed.error = AppHttpException(503, 'x');
        await feed.askedAtLeast(4);
        await pumpEventQueue();
        expect(c.status, AppUpdateStatus.available);
        expect(c.latest, isNotNull);
      },
    );

    test('a background check that finds something newer says so', () async {
      feed.dev = fakeSums('0.18.2-dev.109000');
      final c = controller(interval: const Duration(milliseconds: 1));
      await c.start();
      expect(c.status, AppUpdateStatus.upToDate);

      feed.dev = fakeSums('0.18.2-dev.109010');
      await feed.askedAtLeast(4);
      await pumpEventQueue();
      expect(c.status, AppUpdateStatus.available);
    });

    test(
      'the last update download is cleared on start, for an installed copy',
      () async {
        await controller().start();
        expect(installer.cleanups, 1);
      },
    );
  });

  group('installing', () {
    test('an installed copy runs the newer setup', () async {
      final c = controller();
      await c.start();
      expect(c.canInstall, isTrue);
      final seen = <AppUpdateStatus>[];
      c.addListener(() => seen.add(c.status));
      await c.install();
      expect(installer.runs.single.version, c.latest!.version);
      expect(seen, contains(AppUpdateStatus.downloading));
      expect(c.status, AppUpdateStatus.installing);
    });

    test('a portable copy is sent to the release page instead', () async {
      installer.installed = false;
      final c = controller();
      await c.start();
      expect(c.status, AppUpdateStatus.available);
      expect(c.canInstall, isFalse);
      await c.install();
      expect(installer.runs, isEmpty);
    });

    test(
      'a release from before the installer cannot be run in place',
      () async {
        feed.dev = fakeSums('0.18.2-dev.109780', setup: false);
        final c = controller();
        await c.start();
        expect(c.status, AppUpdateStatus.available);
        expect(c.canInstall, isFalse);
      },
    );

    test('a failed install says so, keeps the release, and warns', () async {
      recordKeptLines();
      installer.failure = UpdateIntegrityException('x.exe', 'a', 'b');
      final c = controller();
      await c.start();
      await c.install();
      expect(c.status, AppUpdateStatus.installFailed);
      expect(c.latest, isNotNull, reason: 'so it can be tried again');
      expect(c.busy, isFalse);
      final lines = keptAbout(
        '[AppUpdate] installing 0.18.2-dev.109780 failed',
      );
      expect(lines, hasLength(1));
      expect(keptLevelOf(lines.single), KeptLevel.warning);
    });

    test('the channel cannot be switched under a running install', () async {
      final gate = installer.gate = Completer<void>();
      final c = controller();
      await c.start();
      final running = c.install();
      await pumpEventQueue();
      expect(c.busy, isTrue);
      await c.setChannel(AppUpdateChannel.stable);
      expect(c.channel, AppUpdateChannel.dev);
      gate.complete();
      await running;
    });
  });
}
