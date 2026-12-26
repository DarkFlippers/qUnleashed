import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/dialogs/confirm.dart';
import 'package:qunleashed/components/progress_button.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/firmware/directory.dart';
import 'package:qunleashed/pages/devices/firmware/source.dart';
import 'package:qunleashed/pages/devices/firmware/update_state.dart';
import 'package:qunleashed/pages/devices/firmware/update_tracker.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_update_button.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'fake_device.dart';
import 'firmware_fixture.dart';
import 'kept_lines.dart';

/// What is asked before a firmware goes over Bluetooth. #750.
///
/// Half of the Bluetooth installs that upload a whole build take longer than
/// 36 minutes, against 11 with a cable, and the app said so nowhere.
void main() {
  late DeviceController device;
  late FakeFlipperClient client;
  var installs = 0;

  setUp(() {
    (device, client) = mountedDevice();
    client.arriveQuietly();
    installs = 0;
    addTearDown(
      () => FirmwareUpdateTracker.instance.clear((
        deviceId: client.scopedDeviceId,
        uid: null,
      )),
    );
  });

  Future<UpdateState> install({
    required FirmwareSource source,
    required FlipperClient client,
    required void Function(UpdateState) onState,
  }) async {
    installs++;
    return const UpdateDone();
  }

  /// The button for `unlshd-091`, with [installed] on the Flipper.
  Future<void> show(
    WidgetTester tester, {
    String installed = 'unlshd-090',
  }) async {
    await tester.pumpWidget(
      wrapWithDevice(
        FirmwareUpdateButton(
          // As the card builds it: a new version on the Flipper is a new State.
          key: ValueKey(installed),
          entry: unleashed,
          fetchState: FirmwareFetchState.ready,
          latestVersion: 'unlshd-091',
          deviceVersion: installed,
          deviceInfo: const {},
          selectedChannelId: 'release',
          selectedVariant: UnleashedVariant.base,
          client: client,
          install: install,
        ),
        device,
      ),
    );
    await tester.pump();
  }

  /// Not `pumpAndSettle`: the button moves for as long as the question is open.
  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
  }

  final update = find.byType(ProgressButton);
  final yes = find.widgetWithText(TextButton, l10n.commonInstall);
  final no = find.widgetWithText(TextButton, l10n.commonCancel);

  group('over Bluetooth', () {
    setUp(() => client.connectedDevice = ble('A'));

    testWidgets('recommends a cable, and installs on yes', (tester) async {
      await show(tester);
      await tap(tester, update);

      expect(find.text(l10n.fwuBluetoothOrCableMessage), findsOneWidget);
      expect(installs, 0, reason: 'not before the answer');

      await tap(tester, yes);
      expect(installs, 1);
      await closeDevice(tester, device);
    }, variant: _withUsb);

    testWidgets('installs nothing on no', (tester) async {
      await show(tester);
      await tap(tester, update);
      await tap(tester, no);

      expect(installs, 0);
      expect(
        tester.widget<ProgressButton>(update).onPressed,
        isNotNull,
        reason: 'it can be pressed again once the Flipper is on a cable',
      );
      await closeDevice(tester, device);
    });

    // iPhone and iPad have no USB connection to a Flipper.
    testWidgets('names no cable where there is no USB', (tester) async {
      await show(tester);
      await tap(tester, update);

      expect(find.text(l10n.fwuBluetoothMessage), findsOneWidget);
      expect(find.text(l10n.fwuBluetoothOrCableMessage), findsNothing);

      await tap(tester, yes);
      expect(installs, 1);
      await closeDevice(tester, device);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    // A Flipper that reconnects meanwhile shows no version at first.
    testWidgets('says that a yes came too late for its button', (tester) async {
      recordKeptLines();
      await show(tester);
      await tap(tester, update);
      await show(tester, installed: '-');
      await tap(tester, yes);

      expect(installs, 0);
      expect(keptAbout('nothing was installed'), hasLength(1));
      await closeDevice(tester, device);
    });

    // It has asked already, and usually has nothing to upload.
    testWidgets('does not ask a second time for a reinstall', (tester) async {
      await show(tester, installed: 'unlshd-091');
      await tap(tester, find.text(l10n.fwuReinstall));
      await tap(
        tester,
        find.widgetWithText(TextButton, l10n.fwuReinstallConfirm),
      );

      expect(find.byType(QConfirmDialog), findsNothing);
      expect(installs, 1);
      await closeDevice(tester, device);
    });
  });

  testWidgets('a Flipper on a cable is not asked about', (tester) async {
    client.connectedDevice = usb('A');
    await show(tester);
    await tap(tester, update);

    expect(find.byType(QConfirmDialog), findsNothing);
    expect(installs, 1);
    await closeDevice(tester, device);
  });
}

const _withUsb = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.windows,
  TargetPlatform.macOS,
  TargetPlatform.linux,
});
