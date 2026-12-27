import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/config.dart';
import 'package:qunleashed/components/progress_button.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/firmware/directory.dart';
import 'package:qunleashed/pages/devices/firmware/install_failure.dart';
import 'package:qunleashed/pages/devices/firmware/source.dart';
import 'package:qunleashed/pages/devices/firmware/update_state.dart';
import 'package:qunleashed/pages/devices/firmware/update_tracker.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_update_button.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'firmware_fixture.dart';
import 'picker_fakes.dart';

/// The firmware button once a build could not be downloaded - #687.
///
/// Unleashed's list of versions and its builds are on different hosts, so a
/// network that blocks only the second leaves a card that looks healthy until
/// INSTALL is pressed. The failure then had one way to reach the user, a toast
/// raised by the State that was pressed - and thirty seconds of nothing
/// arriving is long enough to have replaced that State.
///
/// What counts as such a failure is in `firmware_installer_test.dart`.

const _failed = UpdateDownloadFailed('builds.example');
final _reason = l10n.fwuDescDownloadFailed('builds.example');

final _install = l10n.fwuLabelInstall.toUpperCase();
final _update = l10n.fwuLabelUpdate.toUpperCase();
final _noUpdate = l10n.fwuLabelNoUpdate.toUpperCase();
final _repair = l10n.fwuLabelRepair.toUpperCase();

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
    // A process-wide singleton: a failure left here is said in the next case.
    addTearDown(() {
      for (final id in ['fake', 'other']) {
        FirmwareUpdateTracker.instance.clear((deviceId: id, uid: null));
      }
    });
  });

  /// Publishes nothing before the end, as a local file being unpacked does
  /// not: what the button says meanwhile has to be the button's own doing.
  Future<UpdateState> install({
    required FirmwareSource source,
    required FlipperClient client,
    required void Function(UpdateState) onState,
  }) async {
    installed.add(source);
    ending = Completer<UpdateState>();
    final state = await ending.future;
    onState(state);
    return state;
  }

  /// The button as the card builds it, key included: a change to any of these
  /// but [fetchState] is a new State.
  FirmwareUpdateButton button({
    FirmwareEntry? entry,
    UnleashedVariant variant = UnleashedVariant.extraPacks,
    String channel = 'release',
    String? latest = 'unlshd-098',
    String onFlipper = 'unlshd-097',
    FirmwareFetchState fetchState = FirmwareFetchState.ready,
  }) => FirmwareUpdateButton(
    key: ValueKey(
      '${(entry ?? unleashed).shortName}:$channel:${variant.name}:$latest:'
      '$onFlipper',
    ),
    entry: entry ?? unleashed,
    fetchState: fetchState,
    latestVersion: latest,
    deviceVersion: onFlipper,
    deviceInfo: const {},
    selectedChannelId: channel,
    selectedVariant: variant,
    client: client,
    links: LinkService.instance,
    onRetry: () async {},
    install: install,
  );

  /// The build already on the Flipper, so NO UPDATE and a reinstall link.
  FirmwareUpdateButton upToDate({
    FirmwareFetchState fetchState = FirmwareFetchState.ready,
  }) => button(
    variant: UnleashedVariant.base,
    onFlipper: 'unlshd-098',
    fetchState: fetchState,
  );

  Future<void> show(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(wrapWithDevice(child, device));
    await tester.pump();
  }

  Future<void> press(WidgetTester tester) async {
    await tester.tap(find.byType(ProgressButton));
    await tester.pump();
  }

  /// Ends the install in flight, and lets the button hear of it.
  Future<void> end(WidgetTester tester, UpdateState state) async {
    ending.complete(state);
    await tester.pump();
    await tester.pump();
  }

  /// Presses the reinstall link and says yes to the question.
  Future<void> reinstall(WidgetTester tester) async {
    await tester.tap(find.text(l10n.fwuReinstall));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.fwuReinstallConfirm));
    // The dialog closing: not pumpAndSettle, because the bar the install puts
    // up has no end of its own.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(installed, hasLength(1), reason: 'the control: it was started');
  }

  /// Presses the button, then fails the download with the State that was
  /// pressed still there. The toast is gone by the time it returns.
  Future<void> failDownload(WidgetTester tester) async {
    await press(tester);
    await end(tester, _failed);
    await drainToast(tester);
  }

  testWidgets('says why in a toast, and still does once it has gone', (
    tester,
  ) async {
    await show(tester, button());
    await press(tester);
    await end(tester, _failed);

    // The sentence itself, not wrapped in "Firmware update failed: ...".
    expect(find.text(_reason), findsNWidgets(2), reason: 'toast and card');

    await drainToast(tester);
    expect(find.text(_reason), findsOneWidget);
    expect(_progress(tester).text, _install);
    expect(_progress(tester).onPressed, isNotNull);

    await closeDevice(tester, device);
  });

  // The report. A blocked server can take thirty seconds to fail, and a variant
  // chosen in that time is a new State: the one that was pressed is gone by the
  // time there is something to say.
  testWidgets('says why on the button that replaced the one pressed', (
    tester,
  ) async {
    await show(tester, button());
    await press(tester);

    await show(tester, button(variant: UnleashedVariant.base));
    expect(
      _progress(tester).text,
      l10n.fwuLabelDownload.toUpperCase(),
      reason: 'the control: the download carries on under the new State',
    );
    await end(tester, _failed);

    expect(find.text(_reason), findsOneWidget);
    expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);
    // The base build is a newer one of what is on the Flipper, where the extra
    // packs were another variant and so an INSTALL.
    expect(_progress(tester).text, _update);
    expect(_progress(tester).onPressed, isNotNull);

    await closeDevice(tester, device);
  });

  // Swiping to the other firmware, or leaving the page: nothing on screen when
  // it fails, and the button built again afterwards.
  testWidgets('says why on a button built after it failed', (tester) async {
    await show(tester, button());
    await press(tester);
    await show(tester, const SizedBox());
    await end(tester, _failed);

    await show(tester, button());

    expect(find.text(_reason), findsOneWidget);

    await closeDevice(tester, device);
  });

  testWidgets('the next install takes the reason away', (tester) async {
    await show(tester, button());
    await failDownload(tester);

    await press(tester);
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
    await show(tester, button());
    await failDownload(tester);

    await tester.tap(find.text(l10n.fwuInstallFromFile));
    await tester.pump();
    await tester.pump();

    expect(installed.last, isA<LocalFirmwareSource>());
    expect(find.text(_reason), findsNothing);

    await end(tester, const UpdateDone());
    await closeDevice(tester, device);
  });

  // Nothing was started, so nothing has changed.
  testWidgets('stays when no file is picked', (tester) async {
    FilePickerPlatform.instance = StubFilePicker();
    await show(tester, button());
    await failDownload(tester);

    await tester.tap(find.text(l10n.fwuInstallFromFile));
    await tester.pump();
    await tester.pump();

    expect(installed, hasLength(1), reason: 'the control: none was started');
    expect(find.text(_reason), findsOneWidget);
    expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);

    await closeDevice(tester, device);
  });

  // An ordinary failure is about that install, and says nothing about the next
  // one: it goes with its toast, as it did.
  testWidgets('another failure is not kept', (tester) async {
    await show(tester, button());
    await press(tester);
    await end(tester, const UpdateError('link lost', InstallFailure.linkLost));

    expect(find.text(l10n.fwuFailed('link lost')), findsOneWidget);
    await drainToast(tester);
    expect(find.textContaining('link lost'), findsNothing);
    expect(find.text(l10n.fwuInstallFromFile), findsNothing);
    // Held, it would have the next State offer an INSTALL here.
    await show(tester, upToDate());
    expect(_progress(tester).text, _noUpdate);

    await closeDevice(tester, device);
  });

  // A Flipper that reconnects during the install shows no version until it has
  // said it, so the button that was pressed is gone by the time the install
  // fails. It ended without a word. #751.
  testWidgets('another failure reaches the user after a reconnect too', (
    tester,
  ) async {
    await show(tester, button());
    await press(tester);
    await show(tester, button(onFlipper: '-'));
    await end(tester, const UpdateError('link lost', InstallFailure.linkLost));

    expect(find.text(l10n.fwuFailed('link lost')), findsOneWidget);

    await drainToast(tester);
    await closeDevice(tester, device);
  });

  testWidgets('a disconnect the user asked for is not told as a failure', (
    tester,
  ) async {
    await show(tester, button());
    await press(tester);
    await end(tester, const UpdateError('gone', InstallFailure.disconnected));

    expect(find.text(l10n.fwuFailed('gone')), findsNothing);

    await closeDevice(tester, device);
  });

  // The changelog page hosts a second button over the card's, which stays
  // mounted under it. The card's failure is over once that one has installed
  // something, however it ended.
  testWidgets('goes from every button once one of them installs', (
    tester,
  ) async {
    final underneath = GlobalKey();
    Widget both({required bool page}) => Column(
      children: [
        KeyedSubtree(key: underneath, child: button()),
        if (page) KeyedSubtree(key: const Key('page'), child: button()),
      ],
    );
    await show(tester, both(page: false));
    await failDownload(tester);
    expect(find.text(_reason), findsOneWidget, reason: 'the control');

    await show(tester, both(page: true));
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('page')),
        matching: find.byType(ProgressButton),
      ),
    );
    await tester.pump();
    await end(tester, const UpdateError('link lost', InstallFailure.linkLost));

    expect(find.text(_reason), findsNothing);

    await drainToast(tester);
    await closeDevice(tester, device);
  });

  // The button for the other firmware, one swipe away.
  testWidgets('is about the firmware that failed', (tester) async {
    await show(tester, button());
    await failDownload(tester);

    await show(tester, button(entry: official));
    expect(find.text(_reason), findsNothing);

    await show(tester, button());
    expect(find.text(_reason), findsOneWidget);

    await closeDevice(tester, device);
  });

  // The failure is the pressed Flipper's, whichever one is on screen when it
  // lands.
  testWidgets('is about the Flipper that failed', (tester) async {
    await show(tester, button());
    await press(tester);

    client.scopedDeviceId = 'other';
    await show(tester, button(onFlipper: 'unlshd-096'));
    await end(tester, _failed);
    expect(find.text(_reason), findsNothing);

    client.scopedDeviceId = 'fake';
    await show(tester, button());
    expect(find.text(_reason), findsOneWidget);

    await closeDevice(tester, device);
  });

  group('for a Flipper in DFU', () {
    testWidgets('leaves REPAIR as it is', (tester) async {
      client.depart();
      device.setDfuPresent(true);
      await show(tester, button());
      await press(tester);
      await end(tester, _failed);

      expect(_progress(tester).text, _repair);
      expect(_progress(tester).onPressed, isNotNull);
      expect(find.text(_reason), findsNWidgets(2), reason: 'toast and card');
      expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);

      await drainToast(tester);
      await closeDevice(tester, device);
    });

    // An app opened to repair one has connected to nothing, so there is no id
    // to hold the failure under. The button that was pressed says it still.
    testWidgets('says why without a Flipper ever connected', (tester) async {
      client
        ..depart()
        ..scopedDeviceId = null;
      device.setDfuPresent(true);
      await show(tester, button());
      await press(tester);
      await end(tester, _failed);

      expect(_progress(tester).text, _repair);
      expect(find.text(_reason), findsNWidgets(2), reason: 'toast and card');

      await drainToast(tester);
      await closeDevice(tester, device);
    });
  });

  group('is not said', () {
    testWidgets('on the custom channel, which downloads nothing', (
      tester,
    ) async {
      await show(tester, button());
      await failDownload(tester);

      // With no version, as the card has it: the feed lists no such channel.
      await show(
        tester,
        button(channel: kCustomFirmwareChannelId, latest: null),
      );
      await tester.pump();

      expect(find.text(_reason), findsNothing);
      expect(find.text(l10n.fwuDescPickInstall), findsOneWidget);
      expect(find.text(l10n.fwuInstallFromFile), findsNothing);

      await closeDevice(tester, device);
    });

    // Installed from a file on another computer, say. The failure is still
    // the last thing that happened here, and is no longer about anything.
    testWidgets('once the Flipper has the build', (tester) async {
      await show(tester, button(variant: UnleashedVariant.base));
      await failDownload(tester);

      await show(tester, upToDate());

      expect(_progress(tester).text, _noUpdate);
      expect(_progress(tester).onPressed, isNull);
      expect(find.text(_reason), findsNothing);

      await closeDevice(tester, device);
    });

    testWidgets('with no Flipper to install on', (tester) async {
      await show(tester, button());
      await failDownload(tester);

      client.depart();
      await show(tester, button(fetchState: FirmwareFetchState.failed));

      expect(_progress(tester).text, l10n.fwuLabelNoConnection.toUpperCase());
      expect(_progress(tester).onPressed, isNull);
      expect(find.text(_reason), findsNothing);

      await closeDevice(tester, device);
    });

    // The base state there is enabled too, but a press of it fetches the list.
    testWidgets('over a RETRY for the list of versions', (tester) async {
      await show(tester, button());
      await failDownload(tester);

      await show(
        tester,
        button(latest: null, fetchState: FirmwareFetchState.failed),
      );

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
  group('a reinstall that failed to download', () {
    testWidgets('says why, and can be tried again', (tester) async {
      await show(tester, upToDate());
      expect(_progress(tester).text, _noUpdate, reason: 'the control');

      await reinstall(tester);
      await end(tester, _failed);
      await drainToast(tester);

      expect(find.text(_reason), findsOneWidget);
      expect(_progress(tester).text, _install);

      // From the button this time, not from the link.
      await failDownload(tester);

      expect(installed, hasLength(2), reason: 'the control: it was pressed');
      expect(find.text(_reason), findsOneWidget);
      expect(_progress(tester).text, _install);

      await closeDevice(tester, device);
    });

    // A network that blocks both servers. The reinstall link is hidden then,
    // so this is the only way left to a file.
    testWidgets('is still said once the list cannot be fetched either', (
      tester,
    ) async {
      await show(tester, upToDate());
      await reinstall(tester);
      await end(tester, _failed);
      await drainToast(tester);

      await show(tester, upToDate(fetchState: FirmwareFetchState.failed));

      expect(_progress(tester).text, _install);
      expect(find.text(_reason), findsOneWidget);
      expect(find.text(l10n.fwuInstallFromFile), findsOneWidget);

      await closeDevice(tester, device);
    });

    testWidgets('says why on the button that replaced the one pressed', (
      tester,
    ) async {
      await show(tester, upToDate());
      await reinstall(tester);
      await show(tester, const SizedBox());
      await end(tester, _failed);

      await show(tester, upToDate());

      expect(find.text(_reason), findsOneWidget);
      expect(_progress(tester).text, _install);

      await closeDevice(tester, device);
    });

    // Something newer has answered it: the Flipper has another build now.
    testWidgets('is over once the Flipper has another version', (tester) async {
      await show(tester, upToDate());
      await reinstall(tester);
      await end(tester, _failed);
      await drainToast(tester);

      await show(
        tester,
        button(
          variant: UnleashedVariant.base,
          latest: 'unlshd-099',
          onFlipper: 'unlshd-099',
        ),
      );

      expect(_progress(tester).text, _noUpdate);
      expect(find.text(_reason), findsNothing);

      await closeDevice(tester, device);
    });

    // A pull to refresh: nothing is known until the answer is in.
    testWidgets('gives way to CHECKING', (tester) async {
      await show(tester, upToDate());
      await reinstall(tester);
      await end(tester, _failed);
      await drainToast(tester);

      await show(tester, upToDate(fetchState: FirmwareFetchState.loading));
      expect(_progress(tester).text, l10n.fwuLabelChecking.toUpperCase());
      expect(_progress(tester).onPressed, isNull);

      await show(tester, upToDate());
      expect(find.text(_reason), findsOneWidget);

      await closeDevice(tester, device);
    });
  });
}
