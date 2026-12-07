import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/app_update/app_version.dart';
import 'package:qunleashed/services/app_update/controller.dart';
import 'package:qunleashed/services/app_update/release_feed.dart';
import 'package:qunleashed/services/app_update/settings.dart';
import 'package:qunleashed/services/app_update/windows_installer.dart';
import 'package:qunleashed/services/build_identity.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:qunleashed/services/http/app_http.dart';
import 'package:qunleashed/services/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_update_fakes.dart';
import 'kept_lines.dart';

/// Exactly one kept line containing [fragment], kept at [level].
///
/// Safe from `LogService`'s fold of a repeated line: every line asserted on
/// here is logged once by a fresh controller, and `flutter_test_config.dart`
/// forgets the last line between tests.
void expectKeptOnce(String fragment, KeptLevel level) {
  final lines = keptAbout(fragment);
  expect(lines, hasLength(1), reason: 'kept: $keptLines');
  expect(keptLevelOf(lines.single), level);
}

void main() {
  late FakeReleaseServer feed;
  late FakeInstaller installer;
  late FlipperActivity activity;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    feed = FakeReleaseServer();
    installer = FakeInstaller();
    activity = FlipperActivity();
  });

  AppUpdateController controller({
    BuildStamp? stamp,
    bool platform = true,
    Duration interval = const Duration(hours: 6),
  }) {
    final c = AppUpdateController(
      activity: activity,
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

  final release = fakeStamp('0.18.1', '109000', BuildChannel.release);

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
      final c = controller(stamp: release);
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
      final c = controller(stamp: release);
      await c.start();
      expect(c.status, AppUpdateStatus.upToDate);
      await c.setChannel(AppUpdateChannel.dev);
      expect(c.status, AppUpdateStatus.available);
      expect(c.offer!.version, AppVersion.tryParse('0.18.2-dev.109780'));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('app_update.channel'), 'dev');
    });

    test('an answer for the channel the user just left is dropped', () async {
      final c = controller(stamp: release);
      // Only the first request - Stable's, from start() - is held. The
      // Development check that replaces it answers first, and Stable's answer
      // ("nothing newer") arrives after it, for a question nobody asks now.
      final stale = feed.holdNext = Completer<void>();
      final first = c.start();
      await pumpEventQueue();
      await c.setChannel(AppUpdateChannel.dev);
      expect(c.status, AppUpdateStatus.available);

      stale.complete();
      await first;
      expect(c.status, AppUpdateStatus.available);
      expect(c.offer!.track, ReleaseTrack.dev);
    });
  });

  group('checking', () {
    test('a newer build is offered, and only a newer one', () async {
      final c = controller();
      await c.start();
      expect(c.status, AppUpdateStatus.available);
      expect(c.offer!.version, AppVersion.tryParse('0.18.2-dev.109780'));

      feed.dev = fakeSums('0.18.2-dev.109000');
      await c.checkNow();
      expect(c.status, AppUpdateStatus.upToDate);
      expect(c.offer, isNull);
    });

    test(
      'a release of the version being built toward outranks its dev builds',
      () async {
        feed.stable = fakeSums('0.18.2');
        final c = controller(
          stamp: fakeStamp('0.18.2', '109780', BuildChannel.dev),
        );
        await c.start();
        expect(c.offer!.track, ReleaseTrack.stable);
        expect(c.offer!.version, const AppVersion(0, 18, 2));
      },
    );

    test(
      'a check the user asked for shows itself, and keeps the offer',
      () async {
        final c = controller();
        await c.start();
        final hold = feed.holdNext = Completer<void>();
        final running = c.checkNow();
        await pumpEventQueue();
        expect(c.status, AppUpdateStatus.checking);
        expect(c.offer, isNotNull, reason: 'still on offer while it checks');
        hold.complete();
        await running;
      },
    );

    test(
      'a check the user asked for that fails says so, keeps the known build, '
      'and logs it',
      () async {
        recordKeptLines();
        final c = controller();
        await c.start();
        expect(c.status, AppUpdateStatus.available);

        feed.error = AppHttpException(503, 'x');
        await c.checkNow();
        expect(c.status, AppUpdateStatus.checkFailed);
        expect(c.offer, isNotNull);
        expect(c.canInstall, isTrue);
        expectKeptOnce(
          '[AppUpdate] checking the dev channel failed',
          KeptLevel.caught,
        );
      },
    );

    test('a first check that fails says so', () async {
      feed.error = AppHttpException(503, 'x');
      final c = controller();
      await c.start();
      expect(c.status, AppUpdateStatus.checkFailed);
      expect(c.offer, isNull);
    });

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
        expect(c.offer, isNotNull);
      },
    );

    test(
      'a background check that fails keeps a failed install on screen',
      () async {
        installer.failure = UpdateIntegrityException('x.exe', 'a', 'b');
        final c = controller(interval: const Duration(milliseconds: 1));
        await c.start();
        await c.install();
        expect(c.status, AppUpdateStatus.installFailed);

        feed.error = AppHttpException(503, 'x');
        final asked = feed.asked.length;
        await feed.askedAtLeast(asked + 2);
        await pumpEventQueue();
        expect(c.status, AppUpdateStatus.installFailed);
        expect(c.offer, isNotNull);
      },
    );

    test('a background check waits for one the user is watching', () async {
      final c = controller(interval: const Duration(milliseconds: 1));
      await c.start();
      final hold = feed.holdNext = Completer<void>();
      final checking = c.checkNow();
      await pumpEventQueue();
      expect(c.status, AppUpdateStatus.checking);

      final asked = feed.asked.length;
      // Several 1 ms ticks; one is enough to ask the feed without the guard.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(feed.asked.length, asked, reason: 'no background check ran');

      hold.complete();
      await checking;
      expect(c.status, AppUpdateStatus.available);
    });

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
      'what a check could not read is logged, and it still answers',
      () async {
        recordKeptLines();
        feed.dev = 'not a checksum line\n${fakeSums('0.18.2-dev.109780')}';
        final c = controller();
        await c.start();
        expect(c.status, AppUpdateStatus.available);
        final lines = keptAbout('[AppUpdate] dev channel, 1 problem(s)');
        expect(lines, hasLength(1));
        expect(lines.single, contains('not a checksum line'));
        expect(keptLevelOf(lines.single), KeptLevel.caught);
      },
    );

    test(
      'Development still offers a dev build while the release cannot be read',
      () async {
        recordKeptLines();
        feed.stableError = AppHttpException(503, 'stable');
        final c = controller();
        await c.start();
        expect(c.status, AppUpdateStatus.available);
        expect(c.offer!.track, ReleaseTrack.dev);
        expect(keptAbout('stable: AppHttpException(503'), hasLength(1));
      },
    );

    group('a track that could not be read', () {
      // The dev release is deleted and published again on every push to
      // main: a check in between finds none, which is not an answer (#548).
      final found = AppVersion.tryParse('0.18.2-dev.109780');

      test('keeps the dev build a background check found', () async {
        final c = controller(interval: const Duration(milliseconds: 1));
        await c.start();
        expect(c.offer!.version, found);

        feed.dev = null;
        await feed.askedAtLeast(feed.asked.length + 4);
        await pumpEventQueue();
        expect(c.status, AppUpdateStatus.available);
        expect(c.offer!.version, found);
      });

      test(
        'keeps it for a check the user asked for, whatever the failure',
        () async {
          final c = controller();
          await c.start();
          feed.devError = AppHttpException(503, 'dev');
          await c.checkNow();
          expect(c.status, AppUpdateStatus.available);
          expect(c.offer!.version, found);
        },
      );

      test('gives way to a newer build from the track that was read', () async {
        final c = controller();
        await c.start();
        feed.dev = null;
        feed.stable = fakeSums('0.18.2');
        await c.checkNow();
        expect(c.offer!.track, ReleaseTrack.stable);
        expect(c.offer!.version, const AppVersion(0, 18, 2));
      });

      test('keeps only a build from that track', () async {
        // The release was read, and no longer offers the build found there.
        feed.stable = fakeSums('0.18.2');
        final c = controller();
        await c.start();
        expect(c.offer!.track, ReleaseTrack.stable);

        feed.stable = fakeSums('0.18.1');
        feed.dev = null;
        await c.checkNow();
        expect(c.status, AppUpdateStatus.incomplete);
        expect(c.offer, isNull);
      });

      test(
        'with nothing found before, does not say nothing is newer',
        () async {
          // A check at start that lands while the dev release is replaced: the
          // release is older, and the dev track is silent, not empty.
          feed.dev = null;
          final c = controller();
          await c.start();
          expect(c.status, AppUpdateStatus.incomplete);
          expect(c.offer, isNull);
        },
      );

      test('nor when it is the release that could not be read', () async {
        feed.dev = fakeSums('0.18.2-dev.109000');
        feed.stableError = AppHttpException(503, 'stable');
        final c = controller();
        await c.start();
        expect(c.status, AppUpdateStatus.incomplete);
      });

      test('says so in the log, with the build it still offers', () async {
        recordKeptLines();
        final c = controller();
        await c.start();
        feed.dev = null;
        await c.checkNow();
        expect(c.offer!.version, found);
        expect(keptAbout('still offering $found'), isNotEmpty);
      });

      test('lets go of a build Update finds gone, and does not say nothing is '
          'newer until its track is read', () async {
        final c = controller(interval: const Duration(milliseconds: 1));
        await c.start();
        feed.dev = null;
        await c.checkNow();
        expect(c.offer!.version, found);

        installer.failure = ReleaseGoneException(ReleaseTrack.dev, 'gone');
        await c.install();
        expect(c.status, AppUpdateStatus.incomplete);
        expect(c.offer, isNull);

        // Checked again before it is up, as the status says to, it says the
        // same - by hand, and in the background.
        await c.checkNow();
        expect(c.status, AppUpdateStatus.incomplete);
        await feed.askedAtLeast(feed.asked.length + 4);
        await pumpEventQueue();
        expect(c.status, AppUpdateStatus.incomplete);

        // Up, it is found like any other.
        feed.dev = fakeSums('0.18.2-dev.109900');
        await c.checkNow();
        expect(c.status, AppUpdateStatus.available);
        expect(c.offer!.version, AppVersion.tryParse('0.18.2-dev.109900'));
      });

      test('lets go of a build Update finds gone, and says nothing is newer '
          'when its track has nothing newer', () async {
        final c = controller();
        await c.start();
        feed.dev = null;
        await c.checkNow();
        expect(c.offer!.version, found);

        installer.failure = ReleaseGoneException(ReleaseTrack.dev, 'gone');
        feed.dev = fakeSums('0.18.2-dev.109000');
        await c.install();
        expect(c.status, AppUpdateStatus.upToDate);
        expect(c.offer, isNull);
      });
    });

    test(
      'the last update download is cleared on start, for an installed copy',
      () async {
        await controller().start();
        expect(installer.cleanups, 1);
      },
    );

    test('a portable copy has no update download to clear', () async {
      installer.installed = false;
      await controller().start();
      expect(installer.cleanups, 0);
    });
  });

  group('installing', () {
    test('an installed copy runs the newer setup', () async {
      final c = controller();
      await c.start();
      expect(c.canInstall, isTrue);
      final seen = <AppUpdateStatus>[];
      c.addListener(() => seen.add(c.status));
      await c.install();
      expect(
        installer.runs.single.version,
        AppVersion.tryParse('0.18.2-dev.109780'),
      );
      expect(seen, contains(AppUpdateStatus.downloading));
      expect(c.status, AppUpdateStatus.installing);
      expect(c.offer, isNull, reason: 'no update button while it installs');
    });

    test(
      'download progress reaches the screen once the size is known',
      () async {
        installer.progress = [(10, null), (100, 100)];
        final c = controller();
        await c.start();
        final progress = <double?>[];
        c.addListener(() {
          if (c.status == AppUpdateStatus.downloading) progress.add(c.progress);
        });
        await c.install();
        // Null when it starts and while the size is unknown; 1.0 is never
        // throttled away.
        expect(progress, [null, 1.0]);
      },
    );

    test('a portable copy is sent to the release page instead', () async {
      installer.installed = false;
      final c = controller();
      await c.start();
      expect(c.status, AppUpdateStatus.available);
      expect(c.canInstall, isFalse);
      expect(c.installed, isFalse);
      await c.install();
      expect(installer.runs, isEmpty);
    });

    test('a failed install says so, keeps the release, and warns', () async {
      recordKeptLines();
      installer.failure = UpdateIntegrityException('x.exe', 'a', 'b');
      final c = controller();
      await c.start();
      await c.install();
      expect(c.status, AppUpdateStatus.installFailed);
      expect(c.offer, isNotNull, reason: 'so it can be tried again');
      expect(c.busy, isFalse);
      expectKeptOnce(
        '[AppUpdate] installing 0.18.2-dev.109780 failed',
        KeptLevel.warning,
      );
    });

    test('a release replaced since the check is checked again', () async {
      recordKeptLines();
      final c = controller();
      await c.start();
      // A push to main replaced the dev release the check found.
      installer.failure = ReleaseGoneException(ReleaseTrack.dev, 'gone');
      feed.dev = fakeSums('0.18.2-dev.109790');
      await c.install();
      expect(c.status, AppUpdateStatus.available);
      expect(c.offer!.version, AppVersion.tryParse('0.18.2-dev.109790'));
      expectKeptOnce('is no longer published', KeptLevel.caught);
      expect(keptAbout('failed'), isEmpty);
    });

    test(
      'a release that still lists the missing setup is a failed install',
      () async {
        recordKeptLines();
        final c = controller();
        await c.start();
        // SHA256SUMS is up and the setup it names is not, yet: checking again
        // finds the same file.
        installer.failure = ReleaseGoneException(ReleaseTrack.dev, 'gone');
        await c.install();
        expect(c.status, AppUpdateStatus.installFailed);
        expect(c.offer!.version, AppVersion.tryParse('0.18.2-dev.109780'));
        expectKeptOnce('still lists', KeptLevel.warning);
      },
    );

    test(
      'an app that cannot close for the setup still reads as installing',
      () async {
        recordKeptLines();
        installer.handoffFailure = StateError('window gone');
        final c = controller();
        await c.start();
        await c.install();
        expect(c.status, AppUpdateStatus.installing);
        expectKeptOnce('closing the app failed', KeptLevel.warning);
      },
    );

    test(
      'names the newer build through its install, which offer does not',
      () async {
        final gate = installer.gate = Completer<void>();
        final c = controller();
        await c.start();
        final offered = c.offer;
        expect(offered, isNotNull);
        expect(c.latest, same(offered));

        final running = c.install();
        await pumpEventQueue();
        expect(c.offer, isNull);
        expect(c.latest, same(offered));

        installer.failure = StateError('no setup');
        gate.complete();
        await running;
        expect(c.status, AppUpdateStatus.installFailed);
        expect(c.offer, same(offered));
        expect(c.latest, same(offered));
      },
    );

    test('says what updating now would stop', () async {
      // The app closes for the setup, and what it is doing with the Flipper
      // ends with it (#549).
      final c = controller();
      expect(c.wouldStop, isEmpty);
      final hold = Completer<void>();
      final running = activity.run(
        FlipperWork.firmwareUpdate,
        () => hold.future,
      );
      expect(c.wouldStop, [FlipperWork.firmwareUpdate]);
      hold.complete();
      await running;
      expect(c.wouldStop, isEmpty);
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

    test('a check that finishes during an install does not touch it', () async {
      final c = controller();
      await c.start();
      final hold = feed.holdNext = Completer<void>();
      final checking = c.checkNow();
      await pumpEventQueue();

      final gate = installer.gate = Completer<void>();
      final running = c.install();
      await pumpEventQueue();
      hold.complete();
      await checking;
      expect(c.status, AppUpdateStatus.downloading);

      gate.complete();
      await running;
      expect(c.status, AppUpdateStatus.installing);
    });

    test('no background check runs while an install does', () async {
      final c = controller(interval: const Duration(milliseconds: 1));
      await c.start();
      final gate = installer.gate = Completer<void>();
      final running = c.install();
      final asked = feed.asked.length;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(feed.asked.length, asked);
      gate.complete();
      await running;
    });
  });

  group('an update that did not take', () {
    test('is reported at the next start, and the update is offered as '
        'failed', () async {
      recordKeptLines();
      installer.unfinished =
          'the setup for 0.18.2-dev.109780 left 0.18.2-dev.109000 installed';
      final c = controller();
      await c.start();
      expect(c.status, AppUpdateStatus.installFailed);
      expect(c.offer, isNotNull, reason: 'so it can be tried again');
      expectKeptOnce(
        '[AppUpdate] an update did not install',
        KeptLevel.warning,
      );
    });

    test('is not read for a portable copy', () async {
      installer.installed = false;
      installer.unfinished = 'x';
      final c = controller();
      await c.start();
      expect(c.status, AppUpdateStatus.available);
      expect(installer.unfinished, 'x');
    });
  });
}
