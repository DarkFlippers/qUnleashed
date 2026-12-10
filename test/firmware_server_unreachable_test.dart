import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/progress_button.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/controllers/firmware.dart';
import 'package:qunleashed/pages/devices/firmware/directory.dart';
import 'package:qunleashed/pages/devices/firmware/repository.dart';
import 'package:qunleashed/pages/devices/firmware/source.dart';
import 'package:qunleashed/pages/devices/firmware/update_settings.dart';
import 'package:qunleashed/pages/devices/firmware/update_state.dart';
import 'package:qunleashed/pages/devices/firmware/update_tracker.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_card.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_update_button.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/theme/theme.dart';

import 'firmware_fixture.dart';
import 'kept_lines.dart';
import 'picker_fakes.dart';

/// The firmware card with the update server out of reach - #627.
///
/// A launch that could not fetch the directory settled on the custom channel,
/// because that is the one channel that needs none. The card then offered a
/// file picker and nothing else, and said nothing about the server: someone
/// whose network blocks it had no way to know there was anything to fix.

/// Longer than the button's minimum CHECKING after a retry press.
const _pastRetryShown = Duration(milliseconds: 700);

/// A directory with no release channel, so only the fallback can pick
/// development: the empty selection already reads as release.
Map<String, dynamic> _developmentOnly() => feed([
  channelJson('development', [versionJson('2.0.0')], title: 'Development'),
]);

/// Puts a picker in place for this test and the original back after it.
///
/// `FilePickerPlatform.instance` is process-wide, and a later case that
/// forgot its own stub would otherwise be handed this one's file.
StubFilePicker _picker({List<PlatformFile> files = const []}) {
  final original = FilePickerPlatform.instance;
  addTearDown(() => FilePickerPlatform.instance = original);
  final picker = StubFilePicker(files: files);
  FilePickerPlatform.instance = picker;
  return picker;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final repo = FirmwareRepository.instance;

  setUp(resetFirmwareState);

  group('FirmwareController', () {
    Future<void> withController(
      Future<void> Function(FirmwareController fw) body,
    ) async {
      final fw = FirmwareController();
      await pumpEventQueue();
      try {
        await body(fw);
      } finally {
        fw.dispose();
      }
    }

    test(
      'a launch that cannot reach the server does not settle on custom',
      () async {
        feedFails();

        await withController((fw) async {
          expect(fw.fetchStateFor(unleashed), FirmwareFetchState.failed);
          // The precondition the bug needed: custom is the only channel on
          // offer, so a fallback that picks among them can only pick it.
          expect(fw.channelsFor(unleashed).map((c) => c.id), [
            kCustomFirmwareChannelId,
          ]);
          expect(fw.selectedChannelId(unleashed), FirmwareChannel.release.id);
        });
      },
    );

    // Not the bug - the old fallback found this too, once a directory came.
    // What it guards is the fix: with an empty selection reading as release,
    // a fallback that skipped empty selections would still pass every test
    // that expects release, and leave this one on a channel the feed lacks.
    test('a directory that comes after the failure still picks a channel, '
        'and remembers none', () async {
      feedFails();

      await withController((fw) async {
        feedEvery((_) async => _developmentOnly());
        for (final entry in [unleashed, official]) {
          await repo.retry(entry);
        }
        await pumpEventQueue();

        for (final entry in [unleashed, official]) {
          expect(
            fw.selectedChannelId(entry),
            'development',
            reason: entry.shortName,
          );
          expect(
            UpdateSettingsStore.instance.channelFor(entry.shortName),
            isNull,
            reason: 'nobody chose it',
          );
        }
      });
    });
  });

  group('FirmwareRepository', () {
    // A forced refresh that failed can leave a directory fresh in memory, and
    // `ensure` would answer that without asking the feed.
    test('retry asks the feed even when the directory is fresh', () async {
      await repo.ensure(official);
      expect(parserForEntry(official).isFresh, isTrue);
      final before = fetchCalls;

      await repo.ensure(official);
      expect(fetchCalls, before, reason: 'the control: ensure does not ask');

      await repo.retry(official);
      expect(fetchCalls, before + 1);
    });

    test(
      'an answer the app cannot read is told apart from the network',
      () async {
        feedEvery((_) async => feedOfTheWrongShape());
        await repo.ensure(official);
        expect(repo.stateFor(official), FirmwareFetchState.unreadable);
        expect(repo.stateFor(official).hasFailed, isTrue);

        feedFails();
        await repo.retry(official);
        expect(repo.stateFor(official), FirmwareFetchState.failed);
      },
    );

    // Every other path says a repeated failure once: those are the app asking
    // on its own. A press is a person waiting, and "retry does nothing" needs
    // a line to find.
    test('a retry that fails the same way is said again', () async {
      feedFails();
      await repo.ensure(official);
      expect(keptAbout('ofw directory fetch failed:'), hasLength(1));

      await repo.ensure(official);
      expect(
        keptAbout('ofw directory fetch failed'),
        hasLength(1),
        reason: 'the control: the app asking again says nothing',
      );

      await repo.retry(official);
      expect(keptAbout('ofw directory fetch failed on retry'), hasLength(1));
    });
  });

  group('FirmwareCard', () {
    late DeviceController device;
    late FakeFlipperClient client;

    setUp(() {
      (device, client) = mountedDevice();
      client.arriveQuietly();
      // Official rather than Unleashed: Unleashed resolves its version through
      // a packaged variant among the version's files, and the fixture's feed
      // carries none, so a fetch that works would still show no version.
      QAppThemeController.instance.setActiveFirmware(official);
    });

    Future<void> pumpCard(WidgetTester tester) async {
      await tester.pumpWidget(
        wrapWithDevice(
          const FirmwareCard(deviceVersion: '0.9.0', deviceInfo: {}),
          device,
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    ProgressButton button(WidgetTester tester) =>
        tester.widget<ProgressButton>(find.byType(ProgressButton));

    final retry = l10n.commonRetry.toUpperCase();
    final checking = l10n.fwuLabelChecking.toUpperCase();

    Future<void> chose(String shortName, String channel) async {
      await UpdateSettingsStore.instance.remember(
        shortName,
        channelId: channel,
      );
      UpdateSettingsStore.instance.reset();
    }

    testWidgets('says the server was not reached, and offers a retry and a '
        'file', (tester) async {
      feedFails();
      await pumpCard(tester);

      expect(button(tester).text, retry);
      expect(find.text(l10n.fwuDescServerUnreachable), findsOneWidget);
      expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);
      expect(
        find.text(l10n.fwuDescPickInstall),
        findsNothing,
        reason: 'the custom channel is not what the user chose',
      );

      await closeDevice(tester, device);
    });

    // The button already said CAN'T CHECK for a remembered channel; the
    // dropdown above it showed the first channel on offer, which with no
    // directory is custom.
    testWidgets('the channel dropdown does not claim custom', (tester) async {
      feedFails();
      await pumpCard(tester);

      expect(find.text(l10n.firmwareUnavailable), findsOneWidget);
      expect(find.text(l10n.firmwareChannelCustom), findsNothing);

      await closeDevice(tester, device);
    });

    testWidgets('a remembered channel gets the retry, not custom', (
      tester,
    ) async {
      await chose('ofw', 'development');
      feedFails();
      await pumpCard(tester);

      expect(button(tester).text, retry);
      expect(find.text(l10n.firmwareUnavailable), findsOneWidget);
      expect(find.text(l10n.firmwareChannelCustom), findsNothing);

      await closeDevice(tester, device);
    });

    // A user who chose custom asked for the file picker, and an outage does
    // not change that: no retry over it, and no second way to the same file.
    testWidgets('a remembered custom channel keeps its file install', (
      tester,
    ) async {
      await chose('ofw', kCustomFirmwareChannelId);
      feedFails();
      await pumpCard(tester);

      expect(button(tester).text, l10n.fwuLabelInstall.toUpperCase());
      expect(find.text(l10n.fwuDescPickInstall), findsOneWidget);
      expect(find.text(l10n.firmwareChannelCustom), findsOneWidget);
      expect(find.text(l10n.fwuInstallFromFile), findsNothing);

      await closeDevice(tester, device);
    });

    testWidgets('an answer the app cannot read offers no retry, and does not '
        'blame the connection', (tester) async {
      feedEvery((_) async => feedOfTheWrongShape());
      await pumpCard(tester);

      expect(button(tester).text, l10n.fwuLabelCantCheck.toUpperCase());
      expect(button(tester).onPressed, isNull);
      expect(find.text(l10n.fwuDescServerUnreadable), findsOneWidget);
      expect(find.text(l10n.fwuDescServerUnreachable), findsNothing);
      expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);

      await closeDevice(tester, device);
    });

    // The first page on a default launch, and the one with a variant row:
    // with release read for an empty selection, the row is there before any
    // directory is.
    testWidgets('Unleashed gets the retry too, with its variant row', (
      tester,
    ) async {
      QAppThemeController.instance.setActiveFirmware(unleashed);
      feedFails();
      await pumpCard(tester);

      expect(button(tester).text, retry);
      expect(find.text(l10n.firmwareBuildVariant), findsOneWidget);

      await closeDevice(tester, device);
    });

    testWidgets('retry fetches the list again', (tester) async {
      feedFails();
      await pumpCard(tester);
      expect(button(tester).text, retry);

      feedWorks();
      final before = fetchCalls;
      await tester.tap(find.byType(ProgressButton));
      await tester.pump();
      await tester.pump(_pastRetryShown);

      expect(fetchCalls, before + 1);
      expect(button(tester).text, isNot(retry));
      // findsWidgets: the carousel builds a hidden copy of every slide to
      // measure its height, so the version line is on screen twice.
      expect(find.text('1.0.0'), findsWidgets, reason: 'the version is back');
      expect(find.text(l10n.fwuDescServerUnreachable), findsNothing);

      await closeDevice(tester, device);
    });

    // What a press looks like from start to finish. Offline a lookup fails
    // inside the frame the press drew, so without a minimum the button went
    // RETRY to RETRY and the press looked as though it did nothing.
    testWidgets('a retry shows CHECKING, then RETRY again when it fails', (
      tester,
    ) async {
      final first = Completer<Map<String, dynamic>>();
      feedEvery((_) => first.future);
      await pumpCard(tester);

      expect(button(tester).text, checking);
      expect(find.text(l10n.firmwareLoading), findsOneWidget);
      expect(find.text(l10n.fwuInstallFromFile), findsNothing);

      first.completeError(const SocketException('down'));
      await tester.pump();
      await tester.pump();
      expect(button(tester).text, retry);
      expect(find.text(l10n.firmwareUnavailable), findsOneWidget);

      final second = Completer<Map<String, dynamic>>();
      feedEvery((_) => second.future);
      await tester.tap(find.byType(ProgressButton));
      await tester.pump();

      expect(button(tester).text, checking);
      expect(button(tester).onPressed, isNull, reason: 'one retry at a time');
      expect(find.text(l10n.firmwareLoading), findsOneWidget);
      expect(find.text(l10n.fwuInstallFromFile), findsNothing);

      second.completeError(const SocketException('down'));
      // Long enough for the failure to land, well short of the minimum: the
      // fetch itself no longer reads as loading here.
      await tester.pump(const Duration(milliseconds: 100));
      expect(repo.stateFor(official), FirmwareFetchState.failed);
      expect(
        button(tester).text,
        checking,
        reason: 'held for the minimum, however fast it failed',
      );

      await tester.pump(_pastRetryShown);
      expect(button(tester).text, retry);
      expect(button(tester).onPressed, isNotNull);

      await closeDevice(tester, device);
    });

    // The link takes the custom channel's path without moving to it: a
    // channel chosen is remembered, and the next launch, with the server
    // back, should be where the user was.
    testWidgets('the file link leaves the channel alone', (tester) async {
      final picker = _picker();
      feedFails();
      await pumpCard(tester);

      await tester.tap(find.text(l10n.fwuInstallFromFile));
      await tester.pumpAndSettle();

      expect(picker.calls, 1, reason: 'the control: the link was pressed');
      expect(UpdateSettingsStore.instance.channelFor('ofw'), isNull);
      expect(find.text(l10n.firmwareChannelCustom), findsNothing);
      expect(button(tester).text, retry);

      await closeDevice(tester, device);
    });
  });

  group('FirmwareUpdateButton', () {
    late DeviceController device;
    late FakeFlipperClient client;

    setUp(() {
      (device, client) = mountedDevice();
      addTearDown(
        () => FirmwareUpdateTracker.instance.clear(client.scopedDeviceId),
      );
    });

    Widget button({
      Future<void> Function()? onRetry,
      FirmwareFetchState fetchState = FirmwareFetchState.failed,
      Future<UpdateState> Function({
        required FirmwareSource source,
        required FlipperClient client,
        required void Function(UpdateState) onState,
      })?
      install,
    }) => wrapWithDevice(
      FirmwareUpdateButton(
        entry: unleashed,
        fetchState: fetchState,
        latestVersion: null,
        deviceVersion: '0.9.0',
        deviceInfo: const {},
        selectedChannelId: 'release',
        selectedVariant: UnleashedVariant.extraPacks,
        client: client,
        onRetry: onRetry,
        install: install,
      ),
      device,
    );

    ProgressButton progress(WidgetTester tester) =>
        tester.widget<ProgressButton>(find.byType(ProgressButton));

    final retry = l10n.commonRetry.toUpperCase();

    testWidgets('a press retries rather than installing', (tester) async {
      client.arriveQuietly();
      var retries = 0;
      var installs = 0;
      await tester.pumpWidget(
        button(
          onRetry: () async => retries++,
          install:
              ({required source, required client, required onState}) async {
                installs++;
                return const UpdateDone();
              },
        ),
      );
      await tester.pump();

      await tester.tap(find.byType(ProgressButton));
      await tester.pump(_pastRetryShown);

      expect(retries, 1);
      expect(installs, 0);

      await closeDevice(tester, device);
    });

    // The button is disabled from the frame after a press, so only two
    // presses inside one frame can reach the handler twice.
    testWidgets('two presses in one frame retry once', (tester) async {
      client.arriveQuietly();
      var retries = 0;
      await tester.pumpWidget(button(onRetry: () async => retries++));
      await tester.pump();

      final press = progress(tester).onPressed!;
      press();
      press();
      await tester.pump(_pastRetryShown);

      expect(retries, 1);

      await closeDevice(tester, device);
    });

    // The changelog page is handed a snapshot of the card's state, so it is
    // built without a retry. It gets CAN'T CHECK, and the file link.
    testWidgets('without a retry it says it cannot check', (tester) async {
      client.arriveQuietly();
      await tester.pumpWidget(button());
      await tester.pump();

      expect(progress(tester).text, l10n.fwuLabelCantCheck.toUpperCase());
      expect(progress(tester).onPressed, isNull);
      expect(find.text(l10n.fwuDescServerUnreachable), findsOneWidget);
      expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);

      await closeDevice(tester, device);
    });

    testWidgets('the link installs a picked archive', (tester) async {
      client.arriveQuietly();
      final picker = _picker(
        files: [StubPickedFile(path: '/tmp/fw.tgz', name: 'fw.tgz')],
      );
      FirmwareSource? installed;
      await tester.pumpWidget(
        button(
          onRetry: () async {},
          install:
              ({required source, required client, required onState}) async {
                installed = source;
                onState(const UpdateDone());
                return const UpdateDone();
              },
        ),
      );
      await tester.pump();

      await tester.tap(find.text(l10n.fwuInstallFromFile));
      await tester.pumpAndSettle();

      expect(picker.calls, 1);
      expect(installed, isA<LocalFirmwareSource>());

      await closeDevice(tester, device);
    });

    // The install the button would otherwise offer after a failure fetches
    // the selected channel's build - the thing that is not there. That held
    // while the fetch read failed, and broke the moment a retry moved it on:
    // the failure was still the button's outcome, and an outcome with no
    // version resolved to an enabled INSTALL.
    testWidgets('a picked archive that failed leaves the retry, and the retry '
        'does not turn into an install', (tester) async {
      client.arriveQuietly();
      _picker(
        files: [StubPickedFile(path: '/tmp/fw.tgz', name: 'fw.tgz')],
      );
      var retries = 0;
      var installs = 0;
      Future<UpdateState> failing({
        required FirmwareSource source,
        required FlipperClient client,
        required void Function(UpdateState) onState,
      }) async {
        installs++;
        const failed = UpdateError('bad archive');
        onState(failed);
        return failed;
      }

      Future<void> onRetry() async => retries++;

      await tester.pumpWidget(button(onRetry: onRetry, install: failing));
      await tester.pump();

      await tester.tap(find.text(l10n.fwuInstallFromFile));
      await tester.pump();
      await tester.pump();

      expect(installs, 1, reason: 'the control: the archive was installed');
      expect(find.text(l10n.fwuFailed('bad archive')), findsOneWidget);
      expect(progress(tester).text, retry);
      expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);

      // Pressed through its callback: the failure toast is drawn over it.
      progress(tester).onPressed!();
      await tester.pump(_pastRetryShown);
      expect(retries, 1);
      expect(installs, 1, reason: 'a retry, not a second install');

      // The retry's own effect on the fetch, as the card would pass it down.
      await tester.pumpWidget(
        button(
          onRetry: onRetry,
          install: failing,
          fetchState: FirmwareFetchState.loading,
        ),
      );
      expect(progress(tester).text, l10n.fwuLabelChecking.toUpperCase());
      expect(progress(tester).onPressed, isNull);

      await tester.pumpWidget(
        button(
          onRetry: onRetry,
          install: failing,
          fetchState: FirmwareFetchState.ready,
        ),
      );
      expect(progress(tester).text, l10n.fwuLabelNoUpdate.toUpperCase());
      expect(progress(tester).onPressed, isNull);

      // The six-second failure toast.
      await tester.pump(const Duration(seconds: 7));
      await closeDevice(tester, device);
    });

    // A Flipper stuck in DFU said NO FIRMWARE here, which is a claim about
    // what the server offered.
    testWidgets('a Flipper in DFU gets the retry too', (tester) async {
      device.setDfuPresent(true);
      await tester.pumpWidget(button(onRetry: () async {}));
      await tester.pump();

      expect(progress(tester).text, retry);
      expect(find.text(l10n.fwuLabelNoFirmware.toUpperCase()), findsNothing);
      expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);

      await closeDevice(tester, device);
    });

    // The DFU branch comes before the CHECKING one, and while a fetch ran it
    // fell through to NO FIRMWARE and "Can't connect to update server".
    testWidgets('a Flipper in DFU reads CHECKING while the list is fetched', (
      tester,
    ) async {
      device.setDfuPresent(true);
      await tester.pumpWidget(
        button(onRetry: () async {}, fetchState: FirmwareFetchState.loading),
      );
      await tester.pump();

      expect(progress(tester).text, l10n.fwuLabelChecking.toUpperCase());
      expect(find.text(l10n.fwuDescNoServer), findsNothing);

      await closeDevice(tester, device);
    });
  });
}
