import 'dart:async';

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
import 'package:qunleashed/pages/devices/widgets/install_link_dialog.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'fake_device.dart';
import 'firmware_fixture.dart';

/// The part of [LinkService] the question reads: whether the Flipper is on a
/// cable too, and the way to it.
class _Links extends ChangeNotifier implements LinkService {
  LinkEntry? _cable;

  @override
  LinkEntry? get cableBesideBluetooth => _cable;

  set cable(LinkEntry? value) {
    _cable = value;
    notifyListeners();
  }

  /// What opening the cable does.
  Future<void> Function()? onConnect;

  final opened = <String>[];

  @override
  Future<void> connect(LinkEntry entry) async {
    opened.add(entry.key);
    await onConnect?.call();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What is asked before a firmware goes over Bluetooth. #750.
///
/// Of the installs that upload a whole build, half need more than 36 minutes
/// for that alone, against 11 for all of the update with a cable. The app said
/// so nowhere.
void main() {
  late DeviceController device;
  late FakeFlipperClient client;
  late _Links links;
  var installs = 0;

  /// The connection each install ran on.
  final over = <FlipperLink?>[];

  setUp(() {
    (device, client) = mountedDevice();
    client.arriveQuietly();
    links = _Links();
    addTearDown(links.dispose);
    installs = 0;
    over.clear();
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
    over.add(client.connectedDevice?.link);
    return const UpdateDone();
  }

  /// The button for `unlshd-091`, with [installed] on the Flipper.
  ///
  /// Keyed by it, as the card keys its own.
  Future<void> show(
    WidgetTester tester, {
    String installed = 'unlshd-090',
  }) async {
    await tester.pumpWidget(
      wrapWithDevice(
        FirmwareUpdateButton(
          key: ValueKey(installed),
          entry: unleashed,
          fetchState: FirmwareFetchState.ready,
          latestVersion: 'unlshd-091',
          deviceVersion: installed,
          deviceInfo: const {},
          selectedChannelId: 'release',
          selectedVariant: UnleashedVariant.base,
          client: client,
          links: links,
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
    });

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

    // It has asked already, and usually has nothing to upload.
    testWidgets('does not ask a second time for a reinstall', (tester) async {
      await show(tester, installed: 'unlshd-091');
      await tap(tester, find.text(l10n.fwuReinstall));
      await tap(
        tester,
        find.widgetWithText(TextButton, l10n.fwuReinstallConfirm),
      );

      expect(find.byType(QConfirmDialog), findsNothing);
      expect(find.byType(InstallLinkDialog), findsNothing);
      expect(installs, 1);
      await closeDevice(tester, device);
    });

    // #769.
    group('with the same Flipper on a cable', () {
      final cable = LinkEntry(
        id: 'COM3',
        link: FlipperLink.usb,
        name: 'Flipper A',
        address: 'COM3',
        session: LinkSession.none,
        heard: true,
        activity: LinkActivity.idle,
        device: usb('COM3', serial: 'flip_A'),
      );
      final overUsb = find.widgetWithText(TextButton, l10n.fwuOverUsb);
      final overBluetooth = find.widgetWithText(
        TextButton,
        l10n.fwuOverBluetooth,
      );

      setUp(() {
        links.cable = cable;
        links.onConnect = () async {
          client.connectedDevice = cable.device;
          client.scopedDeviceId = cable.id;
          links.cable = null;
        };
      });

      testWidgets('installs over the cable when that is picked', (
        tester,
      ) async {
        await show(tester);
        await tap(tester, update);
        expect(find.text(l10n.fwuBluetoothOrUsbMessage), findsOneWidget);
        expect(yes, findsNothing);
        await tap(tester, overUsb);

        expect(links.opened, ['usb:COM3']);
        expect(over, [FlipperLink.usb]);
        await closeDevice(tester, device);
      });

      testWidgets('stays on Bluetooth when that is picked', (tester) async {
        await show(tester);
        await tap(tester, update);
        await tap(tester, overBluetooth);

        expect(links.opened, isEmpty);
        expect(over, [FlipperLink.ble]);
        await closeDevice(tester, device);
      });

      // What the text without a cable tells the user to do.
      testWidgets('asks again when it is plugged in meanwhile', (tester) async {
        links.cable = null;
        await show(tester);
        await tap(tester, update);
        expect(find.text(l10n.fwuBluetoothOrCableMessage), findsOneWidget);
        expect(overUsb, findsNothing);

        links.cable = cable;
        await tester.pump();
        expect(find.text(l10n.fwuBluetoothOrUsbTitle), findsOneWidget);
        await tap(tester, overUsb);

        expect(over, [FlipperLink.usb]);
        await closeDevice(tester, device);
      });

      // The Flipper has not said its version on the new link yet, and the card
      // replaces the button for that.
      testWidgets('carries on without the button that asked', (tester) async {
        final opening = Completer<void>();
        final open = links.onConnect!;
        links.onConnect = () async {
          await open();
          await opening.future;
        };
        await show(tester);
        await tap(tester, update);
        await tap(tester, overUsb);
        expect(installs, 0, reason: 'premise: the cable is not open yet');

        await show(tester, installed: '');
        opening.complete();
        await tester.pump();
        await tester.pump();

        expect(over, [FlipperLink.usb]);
        await closeDevice(tester, device);
      });

      // One Flipper, so its uid says which one the install is on before the
      // cable has: a second one over Bluetooth is refused. #747.
      testWidgets('is known on both connections while it installs', (
        tester,
      ) async {
        client.publish(const {'hardware_uid': 'AB12'});
        final ref = (deviceId: 'b-other', uid: 'AB12');
        UpdateState? seen;
        final open = links.onConnect!;
        links.onConnect = () async {
          await open();
          client.forgetInfo();
        };
        addTearDown(
          () => FirmwareUpdateTracker.instance.clear((
            deviceId: 'COM3',
            uid: 'AB12',
          )),
        );
        void look() => seen ??= FirmwareUpdateTracker.instance.stateFor(
          ref,
          unleashed.shortName,
        );
        FirmwareUpdateTracker.instance.addListener(look);
        addTearDown(() => FirmwareUpdateTracker.instance.removeListener(look));

        await show(tester);
        await tap(tester, update);
        await tap(tester, overUsb);

        expect(seen, isNotNull);
        await closeDevice(tester, device);
      });

      testWidgets('says why, and installs nothing, when it does not open', (
        tester,
      ) async {
        links.onConnect = () async => throw StateError('port busy');
        await show(tester);
        await tap(tester, update);
        await tap(tester, overUsb);

        expect(find.byType(Dialog), findsOneWidget);
        await tap(tester, find.text(l10n.commonOk));

        expect(find.byType(Dialog), findsNothing);
        expect(find.text(l10n.fwuUsbNotConnected), findsNothing);
        expect(installs, 0);
        expect(client.connectedDevice?.isBle, isTrue);
        await closeDevice(tester, device);
      });

      // Called off by the user, or a link that dropped midway: neither throws.
      testWidgets('says so when the connect ends without the cable', (
        tester,
      ) async {
        links.onConnect = () async {};
        await show(tester);
        await tap(tester, update);
        await tap(tester, overUsb);

        expect(links.opened, ['usb:COM3']);
        expect(installs, 0);
        expect(find.text(l10n.fwuUsbNotConnected), findsOneWidget);
        expect(tester.widget<ProgressButton>(update).onPressed, isNotNull);
        await drainToast(tester);
        await closeDevice(tester, device);
      });

      // Pulled out while the file picker was open, say.
      testWidgets('says so when the cable is gone by then', (tester) async {
        await show(tester);
        await tap(tester, update);
        // Without telling the question, which would take its USB button away.
        links._cable = null;
        await tap(tester, overUsb);

        expect(links.opened, isEmpty);
        expect(installs, 0);
        expect(find.text(l10n.fwuUsbNotConnected), findsOneWidget);
        await drainToast(tester);
        await closeDevice(tester, device);
      });

      // Over Bluetooth its uid was not known, so only the cable shows that an
      // install is already running on this Flipper. #747.
      testWidgets('refuses a second install that only the cable shows', (
        tester,
      ) async {
        const onCable = (deviceId: 'COM3', uid: null);
        FirmwareUpdateTracker.instance.publish(
          onCable,
          unleashed.shortName,
          const UpdateStarting(),
        );
        addTearDown(() => FirmwareUpdateTracker.instance.clear(onCable));
        await show(tester);
        await tap(tester, update);
        await tap(tester, overUsb);

        expect(links.opened, ['usb:COM3']);
        expect(installs, 0);
        expect(find.text(l10n.fwuDescAlreadyInstalling), findsWidgets);
        await drainToast(tester);
        await closeDevice(tester, device);
      });
    });
  });

  testWidgets('a Flipper on a cable is not asked about', (tester) async {
    client.connectedDevice = usb('A');
    await show(tester);
    await tap(tester, update);

    expect(find.byType(InstallLinkDialog), findsNothing);
    expect(installs, 1);
    await closeDevice(tester, device);
  });
}
