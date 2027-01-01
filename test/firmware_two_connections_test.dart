import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' show RecoveryStep;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/config.dart';
import 'package:qunleashed/components/progress_button.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/firmware/directory.dart';
import 'package:qunleashed/pages/devices/firmware/update_state.dart';
import 'package:qunleashed/pages/devices/firmware/update_tracker.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_update_button.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'firmware_fixture.dart';
import 'picker_fakes.dart';

/// One Flipper connected over Bluetooth and on a cable at once.
///
/// A running install was held by the id of the connection it started on, so
/// over the other one the same Flipper looked like one with nothing running
/// and took a second install, into the same files. #747.
void main() {
  const bluetooth = 'AA:BB:CC:DD:EE:FF';
  // What Android calls every Flipper on a cable.
  const cable = '1155:22336';
  const uid = 'A1B2C3D4';

  final tracker = FirmwareUpdateTracker.instance;
  final otherFirmware = QAppConfig.firmware.firmwares.firstWhere(
    (entry) => entry.shortName != unleashed.shortName,
  );

  late DeviceController device;
  late FakeFlipperClient client;
  late int installs;

  setUp(() {
    resetFirmwareState();
    (device, client) = mountedDevice();
    installs = 0;
    addTearDown(() {
      for (final id in [bluetooth, cable]) {
        // Without a uid the id decides, so this is whatever is held for it.
        tracker.clear((deviceId: id, uid: null));
      }
    });
  });

  /// Puts the Flipper with [uid] on screen, over the connection [id]. Null is
  /// a Flipper that has not said its uid yet.
  void show(String id, String? uid) {
    client
      ..arriveQuietly()
      ..scopedDeviceId = id;
    if (uid != null) client.publish({'hardware_uid': uid});
  }

  /// A button of its own for every call, as the card builds one for a Flipper
  /// that came on screen. An install it starts ends when [until] does.
  Future<void> pumpButton(
    WidgetTester tester, {
    FirmwareEntry? entry,
    String channel = 'release',
    Future<void>? until,
  }) async {
    await tester.pumpWidget(
      wrapWithDevice(
        FirmwareUpdateButton(
          key: UniqueKey(),
          entry: entry ?? unleashed,
          fetchState: FirmwareFetchState.ready,
          latestVersion: '1.0.0',
          deviceVersion: '0.9.0',
          deviceInfo: const {},
          selectedChannelId: channel,
          selectedVariant: UnleashedVariant.extraPacks,
          client: client,
          links: LinkService.instance,
          install:
              ({required source, required client, required onState}) async {
                installs++;
                onState(const UpdateUploading(0.5, fileIndex: 3, fileCount: 9));
                await until;
                onState(const UpdateDone());
                return const UpdateDone();
              },
        ),
        device,
      ),
    );
    await tester.pump();
  }

  ProgressButton button(WidgetTester tester) =>
      tester.widget(find.byType(ProgressButton));

  testWidgets('an install over Bluetooth is shown on the cable, and no other '
      'starts there until it is over', (tester) async {
    final over = Completer<void>();
    show(bluetooth, uid);
    await pumpButton(tester, until: over.future);
    await tester.tap(find.byType(ProgressButton));
    await tester.pump();
    expect(installs, 1);

    show(cable, uid);
    await pumpButton(tester);

    expect(button(tester).onPressed, isNull);
    expect(find.text(l10n.fwuDescInstallingPercent(50, 3, 9)), findsOneWidget);

    over.complete();
    await tester.pump();
    await tester.pump();

    expect(button(tester).onPressed, isNotNull);
    await closeDevice(tester, device);
  });

  testWidgets('nor does one of another firmware', (tester) async {
    tracker.publish(
      (deviceId: bluetooth, uid: uid),
      unleashed.shortName,
      const UpdateUploading(0.5),
    );
    show(cable, uid);
    await pumpButton(tester, entry: otherFirmware);

    expect(button(tester).onPressed, isNull);
    expect(find.text(l10n.fwuDescAlreadyInstalling), findsOneWidget);
    await closeDevice(tester, device);
  });

  testWidgets('a download of another firmware that failed is not in the way', (
    tester,
  ) async {
    tracker.publish(
      (deviceId: bluetooth, uid: uid),
      unleashed.shortName,
      const UpdateDownloadFailed('up.unleashedflip.com'),
    );
    show(cable, uid);
    await pumpButton(tester, entry: otherFirmware);

    expect(button(tester).onPressed, isNotNull);
    await closeDevice(tester, device);
  });

  testWidgets('an install on the cable takes the place of a download that '
      'failed over Bluetooth', (tester) async {
    tracker.publish(
      (deviceId: bluetooth, uid: uid),
      unleashed.shortName,
      const UpdateDownloadFailed('up.unleashedflip.com'),
    );
    final over = Completer<void>();
    show(cable, uid);
    await pumpButton(tester, until: over.future);
    await tester.tap(find.byType(ProgressButton));
    await tester.pump();

    expect(installs, 1);
    expect(button(tester).onPressed, isNull);
    expect(find.text(l10n.fwuDescInstallingPercent(50, 3, 9)), findsOneWidget);

    over.complete();
    await tester.pump();
    expect(
      tracker.stateFor((deviceId: bluetooth, uid: uid), unleashed.shortName),
      isNull,
      reason: 'the failure does not come back once the install is over',
    );
    await closeDevice(tester, device);
  });

  testWidgets('a Flipper that was to come back on the cable and came back over '
      'Bluetooth takes another install, which the end of the first leaves '
      'alone', (tester) async {
    final onCable = (deviceId: cable, uid: uid);
    tracker.publish(onCable, unleashed.shortName, const UpdateInstalling());
    show(bluetooth, uid);

    await pumpButton(tester, entry: otherFirmware);
    expect(button(tester).onPressed, isNotNull);

    final over = Completer<void>();
    await pumpButton(tester, until: over.future);
    await tester.tap(find.byType(ProgressButton));
    await tester.pump();
    expect(installs, 1);

    // The cable is back, which ends the first install's wait for it.
    tracker.clear(onCable);
    await pumpButton(tester);
    expect(button(tester).onPressed, isNull);

    over.complete();
    await tester.pump();
    await closeDevice(tester, device);
  });

  for (final (name, entry) in [
    ('the same firmware', unleashed),
    ('another firmware', otherFirmware),
  ]) {
    testWidgets('a Flipper that went to DFU instead of coming back on the '
        'cable takes a repair with $name, and one at a time', (tester) async {
      final onCable = (deviceId: cable, uid: uid);
      tracker.publish(onCable, unleashed.shortName, const UpdateInstalling());
      show(cable, null);
      client.depart();
      device.setDfuPresent(true);
      await pumpButton(tester, entry: entry);

      expect(button(tester).onPressed, isNotNull);
      expect(find.text(l10n.fwuLabelRepair.toUpperCase()), findsOneWidget);

      tracker.publish(
        (deviceId: cable, uid: null),
        unleashed.shortName,
        const UpdateRecovering(RecoveryStep.flashingFirmware, 0.5),
      );
      await tester.pump();
      expect(button(tester).onPressed, isNull);
      await closeDevice(tester, device);
    });
  }

  test('of two Flippers on one cable, the last one is meant until it says '
      'its uid', () {
    tracker
      ..publish(
        (deviceId: cable, uid: uid),
        unleashed.shortName,
        const UpdateDownloadFailed('up.unleashedflip.com'),
      )
      ..publish(
        (deviceId: cable, uid: 'other'),
        unleashed.shortName,
        const UpdateInstalling(),
      );

    expect(
      tracker.stateFor((deviceId: cable, uid: null), unleashed.shortName),
      isA<UpdateInstalling>(),
    );
  });

  testWidgets('another Flipper on the cable takes an install of its own', (
    tester,
  ) async {
    final first = (deviceId: bluetooth, uid: uid);
    tracker.publish(first, unleashed.shortName, const UpdateUploading(0.5));
    show(cable, 'other');
    await pumpButton(tester);

    await tester.tap(find.byType(ProgressButton));
    await tester.pump();

    expect(installs, 1);
    expect(
      tracker.stateFor(first, unleashed.shortName),
      isA<UpdateUploading>(),
      reason: 'and the first one is still held',
    );
    await closeDevice(tester, device);
  });

  testWidgets('two Flippers that take turns on one cable are told apart', (
    tester,
  ) async {
    tracker.publish(
      (deviceId: cable, uid: uid),
      unleashed.shortName,
      const UpdateInstalling(),
    );
    show(cable, 'other');
    await pumpButton(tester);

    expect(button(tester).onPressed, isNotNull);
    await closeDevice(tester, device);
  });

  testWidgets('an install is not lost while the Flipper has not said its uid', (
    tester,
  ) async {
    tracker.publish(
      (deviceId: bluetooth, uid: uid),
      unleashed.shortName,
      const UpdateUploading(0.5),
    );
    show(bluetooth, null);
    await pumpButton(tester);

    expect(button(tester).onPressed, isNull);
    await closeDevice(tester, device);
  });

  // The notice, and for another firmware the text under the button as well.
  for (final (name, running, said) in [
    ('the same firmware', unleashed, 1),
    ('another firmware', otherFirmware, 2),
  ]) {
    testWidgets('an archive is not installed when the Flipper turned out, '
        'while it was picked, to be the one an install of $name is running '
        'on', (tester) async {
      final browsing = Completer<void>();
      FilePickerPlatform.instance = StubFilePicker(
        gate: browsing,
        files: [StubPickedFile(path: '/tmp/fw.tgz', name: 'fw.tgz')],
      );
      tracker.publish(
        (deviceId: bluetooth, uid: uid),
        running.shortName,
        const UpdateUploading(0.5),
      );
      show(cable, null);
      await pumpButton(tester, channel: kCustomFirmwareChannelId);
      await tester.tap(find.byType(ProgressButton));
      await tester.pump();

      show(cable, uid);
      browsing.complete();
      await tester.pump();
      await tester.pump();

      expect(installs, 0);
      expect(find.text(l10n.fwuDescAlreadyInstalling), findsNWidgets(said));
      // Past the notice, whose timer a widget test may not leave behind.
      await tester.pump(const Duration(seconds: 7));
      await closeDevice(tester, device);
    });
  }

  // The bar alone does not say how far it is. #889.
  testWidgets('a download says its percentage, and 100 only at the end', (
    tester,
  ) async {
    show(cable, uid);
    for (final (progress, percent) in [
      (0.0, 0),
      (0.425, 42),
      (0.999, 99),
      (1.0, 100),
    ]) {
      tracker.publish(
        (deviceId: cable, uid: uid),
        unleashed.shortName,
        UpdateDownloading(progress),
      );
      await pumpButton(tester);
      expect(
        find.text(l10n.fwuDescDownloadingPercent(percent)),
        findsOneWidget,
      );
    }
    await closeDevice(tester, device);
  });
}
