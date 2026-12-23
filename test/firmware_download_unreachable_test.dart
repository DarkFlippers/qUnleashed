import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/progress_button.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/firmware/directory.dart';
import 'package:qunleashed/pages/devices/firmware/source.dart';
import 'package:qunleashed/pages/devices/firmware/update_state.dart';
import 'package:qunleashed/pages/devices/firmware/update_tracker.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_update_button.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'firmware_fixture.dart';
import 'picker_fakes.dart';

/// The firmware button once a build could not be downloaded - #687.
///
/// The list of versions and the builds are on different hosts, so a network
/// that blocks only the second leaves a card that looks healthy until INSTALL
/// is pressed. The failure then had one way to reach the user, a toast raised
/// by the State that was pressed - and thirty seconds of nothing arriving is
/// long enough to have replaced that State.
///
/// What counts as such a failure is in `firmware_installer_test.dart`.

const _reason = 'the reason';

final _install = l10n.fwuLabelInstall.toUpperCase();
final _update = l10n.fwuLabelUpdate.toUpperCase();
final _noUpdate = l10n.fwuLabelNoUpdate.toUpperCase();

ProgressButton _progress(WidgetTester tester) =>
    tester.widget<ProgressButton>(find.byType(ProgressButton));

void main() {
  late DeviceController device;
  late FakeFlipperClient client;

  /// What each press of the button installed from, oldest first.
  late List<FirmwareSource> installed;

  /// Ends the install in flight with the state given to it.
  late Completer<UpdateState> ending;

  setUp(() {
    (device, client) = mountedDevice();
    client.arriveQuietly();
    installed = [];
    addTearDown(
      () => FirmwareUpdateTracker.instance.clear(client.scopedDeviceId),
    );
  });

  Future<UpdateState> install({
    required FirmwareSource source,
    required FlipperClient client,
    required void Function(UpdateState) onState,
  }) async {
    installed.add(source);
    ending = Completer<UpdateState>();
    onState(const UpdateDownloading(0));
    final state = await ending.future;
    onState(state);
    return state;
  }

  /// The button as the card builds it, key included: a change to any of these
  /// but [fetchState] is a new State.
  Widget button({
    UnleashedVariant variant = UnleashedVariant.extraPacks,
    String channel = 'release',
    String? latest = 'unlshd-098',
    String onFlipper = 'unlshd-097',
    FirmwareFetchState fetchState = FirmwareFetchState.ready,
  }) => wrapWithDevice(
    FirmwareUpdateButton(
      key: ValueKey('$channel:${variant.name}:$latest:$onFlipper'),
      entry: unleashed,
      fetchState: fetchState,
      latestVersion: latest,
      deviceVersion: onFlipper,
      deviceInfo: const {},
      selectedChannelId: channel,
      selectedVariant: variant,
      client: client,
      onRetry: () async {},
      install: install,
    ),
    device,
  );

  /// Ends the install in flight, and lets the button hear of it.
  Future<void> end(WidgetTester tester, UpdateState state) async {
    ending.complete(state);
    await tester.pump();
    await tester.pump();
  }

  /// Presses the button, then fails the download with the State that was
  /// pressed still there. The toast is gone by the time it returns.
  Future<void> failDownload(WidgetTester tester) async {
    await tester.tap(find.byType(ProgressButton));
    await tester.pump();
    await end(tester, const UpdateDownloadFailed(_reason));
    await drainToast(tester);
  }

  testWidgets('says why in a toast, and still does once it has gone', (
    tester,
  ) async {
    await tester.pumpWidget(button());
    await tester.pump();
    await tester.tap(find.byType(ProgressButton));
    await tester.pump();
    await end(tester, const UpdateDownloadFailed(_reason));

    // The sentence itself, not wrapped in "Firmware update failed: ...".
    expect(find.text(_reason), findsNWidgets(2), reason: 'toast and card');

    await drainToast(tester);
    expect(find.text(_reason), findsOneWidget);
    expect(_progress(tester).text, _install);
    expect(_progress(tester).onPressed, isNotNull);

    await closeDevice(tester, device);
  });

  // The report. A server that is blocked takes thirty seconds to fail, and a
  // variant chosen in that time is a new State: the one that was pressed is
  // gone by the time there is something to say.
  testWidgets('says why on the button that replaced the one pressed', (
    tester,
  ) async {
    await tester.pumpWidget(button());
    await tester.pump();
    await tester.tap(find.byType(ProgressButton));
    await tester.pump();

    await tester.pumpWidget(button(variant: UnleashedVariant.base));
    expect(
      _progress(tester).text,
      l10n.fwuLabelDownload.toUpperCase(),
      reason: 'the control: the download carries on under the new State',
    );
    await end(tester, const UpdateDownloadFailed(_reason));

    expect(find.text(_reason), findsOneWidget);
    expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);
    // What the base build is over the one on the Flipper, where the extra
    // packs were a different type and so an INSTALL.
    expect(_progress(tester).text, _update);
    expect(_progress(tester).onPressed, isNotNull);

    await closeDevice(tester, device);
  });

  // Swiping to the other firmware, or leaving the page: nothing on screen when
  // it fails, and the button built again afterwards.
  testWidgets('says why on a button built after it failed', (tester) async {
    await tester.pumpWidget(button());
    await tester.pump();
    await tester.tap(find.byType(ProgressButton));
    await tester.pump();
    await tester.pumpWidget(wrapWithDevice(const SizedBox(), device));
    await end(tester, const UpdateDownloadFailed(_reason));

    await tester.pumpWidget(button());
    await tester.pump();

    expect(find.text(_reason), findsOneWidget);

    await closeDevice(tester, device);
  });

  testWidgets('the next install takes the reason away', (tester) async {
    await tester.pumpWidget(button());
    await tester.pump();
    await failDownload(tester);

    await tester.tap(find.byType(ProgressButton));
    await tester.pump();
    expect(installed, hasLength(2), reason: 'the control: it was pressed');
    expect(find.text(_reason), findsNothing);

    await end(tester, const UpdateDone());
    expect(find.text(_reason), findsNothing);

    await closeDevice(tester, device);
  });

  testWidgets('the link under it installs a file instead', (tester) async {
    FilePickerPlatform.instance = StubFilePicker(
      files: [StubPickedFile(path: '/tmp/fw.tgz', name: 'fw.tgz')],
    );
    await tester.pumpWidget(button());
    await tester.pump();
    await failDownload(tester);

    await tester.tap(find.text(l10n.fwuInstallFromFile));
    await tester.pump();
    await tester.pump();

    expect(installed.last, isA<LocalFirmwareSource>());
    expect(find.text(_reason), findsNothing);

    await end(tester, const UpdateDone());
    await closeDevice(tester, device);
  });

  // An ordinary failure is about that install, and says nothing about the next
  // one: it goes with its toast, as it did.
  testWidgets('another failure is not kept', (tester) async {
    await tester.pumpWidget(button());
    await tester.pump();
    await tester.tap(find.byType(ProgressButton));
    await tester.pump();
    await end(tester, const UpdateError('link lost'));

    expect(find.text(l10n.fwuFailed('link lost')), findsOneWidget);
    await drainToast(tester);
    expect(find.textContaining('link lost'), findsNothing);
    expect(find.text(l10n.fwuInstallFromFile), findsNothing);

    await closeDevice(tester, device);
  });

  group('is not said', () {
    testWidgets('on the custom channel, which downloads nothing', (
      tester,
    ) async {
      await tester.pumpWidget(button());
      await tester.pump();
      await failDownload(tester);

      await tester.pumpWidget(button(channel: kCustomFirmwareChannelId));
      await tester.pump();

      expect(find.text(_reason), findsNothing);
      expect(find.text(l10n.fwuDescPickInstall), findsOneWidget);
      expect(find.text(l10n.fwuInstallFromFile), findsNothing);

      await closeDevice(tester, device);
    });

    // Installed from a file on another computer, say. The failure is still
    // the last thing that happened here, and is no longer about anything.
    testWidgets('once the Flipper has the build', (tester) async {
      await tester.pumpWidget(button());
      await tester.pump();
      await failDownload(tester);

      await tester.pumpWidget(
        button(variant: UnleashedVariant.base, onFlipper: 'unlshd-098'),
      );
      await tester.pump();

      expect(_progress(tester).text, _noUpdate);
      expect(_progress(tester).onPressed, isNull);
      expect(find.text(_reason), findsNothing);

      await closeDevice(tester, device);
    });

    testWidgets('with no Flipper to install on', (tester) async {
      await tester.pumpWidget(button());
      await tester.pump();
      await failDownload(tester);

      client.depart();
      await tester.pumpWidget(button(fetchState: FirmwareFetchState.failed));
      await tester.pump();

      expect(_progress(tester).text, l10n.fwuLabelNoConnection.toUpperCase());
      expect(_progress(tester).onPressed, isNull);
      expect(find.text(_reason), findsNothing);

      await closeDevice(tester, device);
    });

    // The base state there is enabled too, but a press of it fetches the list.
    testWidgets('over a RETRY for the list of versions', (tester) async {
      await tester.pumpWidget(button());
      await tester.pump();
      await failDownload(tester);

      await tester.pumpWidget(
        button(latest: null, fetchState: FirmwareFetchState.failed),
      );
      await tester.pump();

      expect(_progress(tester).text, l10n.commonRetry.toUpperCase());
      expect(find.text(_reason), findsNothing);
      await tester.tap(find.byType(ProgressButton));
      await tester.pump(const Duration(milliseconds: 700));
      expect(installed, hasLength(1), reason: 'a retry, not an install');

      await closeDevice(tester, device);
    });
  });

  // NO UPDATE has nothing to press, so the reason is dropped under it - except
  // here, where the install that failed was started from its own link.
  testWidgets('a reinstall that failed to download says why', (tester) async {
    await tester.pumpWidget(
      button(variant: UnleashedVariant.base, onFlipper: 'unlshd-098'),
    );
    await tester.pump();
    expect(_progress(tester).text, _noUpdate, reason: 'the control');

    await tester.tap(find.text(l10n.fwuReinstall));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.fwuReinstallConfirm));
    // The dialog closing: not pumpAndSettle, because the progress bar never
    // settles.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(installed, hasLength(1));
    await end(tester, const UpdateDownloadFailed(_reason));
    await drainToast(tester);

    expect(find.text(_reason), findsOneWidget);
    expect(_progress(tester).text, isNot(_noUpdate));
    expect(_progress(tester).onPressed, isNotNull);

    await closeDevice(tester, device);
  });
}
