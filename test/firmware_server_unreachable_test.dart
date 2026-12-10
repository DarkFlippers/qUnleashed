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
import 'picker_fakes.dart';

/// The firmware card with the update server out of reach - #627.
///
/// A launch that could not fetch the directory settled on the custom channel,
/// because that is the one channel that needs none. The card then offered a
/// file picker and nothing else, and said nothing about the server: someone
/// whose network blocks it had no way to know there was anything to fix.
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

    // The half that made it stick: a remembered custom channel is a choice,
    // and one written here would outlive the outage.
    test('nothing is remembered for a launch that could not fetch', () async {
      feedFails();

      await withController((fw) async {
        feedWorks();
        await repo.retry(unleashed);
        await pumpEventQueue();

        expect(fw.selectedChannelId(unleashed), 'release');
        expect(UpdateSettingsStore.instance.channelFor('unlshd'), isNull);
      });
    });
  });

  group('FirmwareRepository.retry', () {
    // A forced refresh that failed leaves a directory inside its TTL, and
    // `ensure` would answer that without asking the server.
    test('asks the server even when the directory is fresh', () async {
      await repo.ensure(official);
      expect(parserForEntry(official).isFresh, isTrue);
      final before = fetchCalls;

      await repo.ensure(official);
      expect(fetchCalls, before, reason: 'the control: ensure does not ask');

      await repo.retry(official);
      expect(fetchCalls, before + 1);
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

    String buttonLabel(WidgetTester tester) =>
        tester.widget<ProgressButton>(find.byType(ProgressButton)).text;

    testWidgets('says the server was not reached, and offers a retry and a '
        'file', (tester) async {
      feedFails();
      await pumpCard(tester);

      expect(buttonLabel(tester), l10n.commonRetry.toUpperCase());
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

    testWidgets('retry fetches the list again', (tester) async {
      feedFails();
      await pumpCard(tester);
      expect(buttonLabel(tester), l10n.commonRetry.toUpperCase());

      feedWorks();
      final before = fetchCalls;
      await tester.tap(find.byType(ProgressButton));
      await tester.pump();
      await tester.pump();

      expect(fetchCalls, before + 1);
      expect(buttonLabel(tester), isNot(l10n.commonRetry.toUpperCase()));
      // findsWidgets: the carousel builds a hidden copy of every slide to
      // measure its height, so the version line is on screen twice.
      expect(find.text('1.0.0'), findsWidgets, reason: 'the version is back');
      expect(find.text(l10n.fwuDescServerUnreachable), findsNothing);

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
      VoidCallback? onRetry,
      Future<UpdateState> Function({
        required FirmwareSource source,
        required FlipperClient client,
        required void Function(UpdateState) onState,
      })?
      install,
    }) => wrapWithDevice(
      FirmwareUpdateButton(
        entry: unleashed,
        fetchState: FirmwareFetchState.failed,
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

    String label(WidgetTester tester) =>
        tester.widget<ProgressButton>(find.byType(ProgressButton)).text;

    testWidgets('a press retries rather than installing', (tester) async {
      client.arriveQuietly();
      var retries = 0;
      var installs = 0;
      await tester.pumpWidget(
        button(
          onRetry: () => retries++,
          install:
              ({required source, required client, required onState}) async {
                installs++;
                return const UpdateDone();
              },
        ),
      );
      await tester.pump();

      await tester.tap(find.byType(ProgressButton));
      await tester.pump();

      expect(retries, 1);
      expect(installs, 0);

      await closeDevice(tester, device);
    });

    // The changelog page is handed a snapshot of the card's state, so it is
    // built without a retry. It keeps the old label, and the file link.
    testWidgets('without a retry it says it cannot check', (tester) async {
      client.arriveQuietly();
      await tester.pumpWidget(button());
      await tester.pump();

      expect(label(tester), l10n.fwuLabelCantCheck.toUpperCase());
      expect(
        tester.widget<ProgressButton>(find.byType(ProgressButton)).onPressed,
        isNull,
      );
      expect(find.text(l10n.fwuDescServerUnreachable), findsOneWidget);
      expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);

      await closeDevice(tester, device);
    });

    testWidgets('the link installs a picked archive', (tester) async {
      client.arriveQuietly();
      final picker = StubFilePicker(
        files: [StubPickedFile(path: '/tmp/fw.tgz', name: 'fw.tgz')],
      );
      FilePickerPlatform.instance = picker;
      FirmwareSource? installed;
      await tester.pumpWidget(
        button(
          onRetry: () {},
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

    // The install the button would otherwise offer again fetches the selected
    // channel's build - the thing that could not be reached.
    testWidgets('a picked archive that failed leaves the retry', (
      tester,
    ) async {
      client.arriveQuietly();
      FilePickerPlatform.instance = StubFilePicker(
        files: [StubPickedFile(path: '/tmp/fw.tgz', name: 'fw.tgz')],
      );
      await tester.pumpWidget(
        button(
          onRetry: () {},
          install:
              ({required source, required client, required onState}) async {
                const failed = UpdateError('bad archive');
                onState(failed);
                return failed;
              },
        ),
      );
      await tester.pump();

      await tester.tap(find.text(l10n.fwuInstallFromFile));
      await tester.pump();
      await tester.pump();

      expect(label(tester), l10n.commonRetry.toUpperCase());
      expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);

      // The six-second failure toast.
      await tester.pump(const Duration(seconds: 7));
      await closeDevice(tester, device);
    });

    // A Flipper stuck in DFU said NO FIRMWARE here, which is a claim about
    // what the server offered.
    testWidgets('a Flipper in DFU gets the retry too', (tester) async {
      device.setDfuPresent(true);
      await tester.pumpWidget(button(onRetry: () {}));
      await tester.pump();

      expect(label(tester), l10n.commonRetry.toUpperCase());
      expect(find.text(l10n.fwuLabelNoFirmware.toUpperCase()), findsNothing);
      expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);

      await closeDevice(tester, device);
    });
  });
}
