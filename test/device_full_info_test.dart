import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/page.dart';
import 'package:qunleashed/pages/devices/widgets/cards/device_info_card.dart';
import 'package:qunleashed/pages/devices/widgets/page_header.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'archive_fakes.dart';
import 'firmware_fixture.dart';
import 'view_size.dart';

/// The device screen's "Full Info" sheet, which had no runtime coverage.
///
/// Recorded as a gap in #407's PR and filed with #413: the sheet is reachable
/// only when `ctrl.isConnected`, which the fixture could not produce until
/// `arriveWithDevice`.
///
/// What is worth pinning here is not that a sheet appears - it is
/// `_openFullInfo`'s **snapshot**. It reads `ctrl.deviceInfoEntries` several
/// times and `ctrl.info` once, all in the one call, and bakes the result into
/// a pushed route; the comment on it says that is deliberate, because there is
/// nothing in a pushed static sheet for a later notification to update.
///
/// **It does not pin the `notifierOf` read**, and it cannot: swapping that
/// call for the listening `DeviceScope.of` survives the case below, because
/// the subscription it would add belongs to the *page's* element - which
/// already depends on the scope from the first line of `build` - and the
/// sheet is built once from the snapshot either way. What holds that read in
/// place is the census in `test/device_scope_listen_test.dart`. #407.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(resetFirmwareState);

  /// The device screen on a phone, with a Flipper connected and [info] on it.
  ///
  /// Narrow on purpose: `DeviceInfoCard`, which carries the button, is built
  /// by `_ConnectedContent` only `if (!wide)`. The hero's own button at 560
  /// and above opens the same method, and cannot be asserted on the same way -
  /// see #417.
  Future<(DeviceController, FakeFlipperClient)> pumpDevicePage(
    WidgetTester tester, {
    bool connected = true,
    Map<String, String> info = const {
      'hardware_name': archiveTestDevice,
      'firmware_version': '1.3.4',
      'hardware_uid': 'A1B2C3D4',
    },
  }) async {
    sizeView(tester, const Size(400, 1400));

    final (device, client) = mountedDevice();
    await tester.pumpWidget(wrapWithDevice(const DeviceTab(), device));
    if (connected) client.arriveWithDevice(info: info);
    await settle(tester);
    return (device, client);
  }

  /// Scrolled to first, which is the difference between this file testing the
  /// sheet and testing the page's height.
  ///
  /// The button sits near the bottom of this file's 1400-tall window - its box
  /// ended at 1372 and `tap` aimed at the label's centre, 1348 - and this
  /// branch moved it down by 67, to a centre of 1415 in a 1400-tall window.
  /// The tap then landed on nothing, the sheet never opened, and the two cases
  /// that open it failed on `findsOneWidget` and `findsWidgets` with nothing
  /// to say that the page above them was what had moved. The third case here
  /// never taps, and its own `findsNothing` *passes* while the sheet is shut,
  /// which is the direction this file is least able to notice.
  ///
  /// 53 of the 67 are #471, the carousel growing from 110 to 163 at a 400-wide
  /// window in this font. The other 14 are #474: with `trailingValue` the
  /// title and the chip take separate runs at that width. Neither is 400 dp of
  /// a real phone - only the text doubles in this font, not the image or the
  /// paddings - but neither is purely an artefact either, and
  /// `firmware_card.dart` has what a device actually sees.
  ///
  /// `ensureVisible` and not a taller window: what this file is about starts
  /// at the tap, and a window sized to clear whatever the page happens to
  /// hold is the same fragility one number further out.
  Future<void> openSheet(WidgetTester tester) async {
    final button = find.text(l10n.deviceFullInfo).first;
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await settle(tester);
  }

  /// [finder] inside the sheet, not on the screen behind it.
  ///
  /// Load-bearing, and the first draft of this file was wrong without it:
  /// `DeviceInfoCard` lists the same entries on the page, so an unscoped
  /// `find.text('1.3.4')` matches the card underneath - and the case below
  /// that claims the sheet ignores a later patch passed for a while by
  /// reading the card that had followed it.
  Finder inSheet(Finder finder) => find.descendant(
    of: find.byType(DraggableScrollableSheet),
    matching: finder,
  );

  testWidgets('opens on the connected device screen and shows the info', (
    tester,
  ) async {
    final (device, _) = await pumpDevicePage(tester);

    await openSheet(tester);

    expect(inSheet(find.text(l10n.deviceRawData)), findsOneWidget);
    // The raw card lists the info map by key, sorted - so these are the
    // controller's own values arriving through `ctrl.info`.
    expect(inSheet(find.text('hardware_uid')), findsOneWidget);
    expect(inSheet(find.text('A1B2C3D4')), findsOneWidget);
    // And the firmware card above it, built from `deviceInfoEntries`.
    expect(inSheet(find.text(l10n.infoFirmwareVersion)), findsOneWidget);
    expect(inSheet(find.text('1.3.4')), findsWidgets);

    await closeDevice(tester, device);
  });

  // The snapshot, which is the whole of why a non-listening read is correct
  // there. A patch that arrives after the sheet is pushed reaches the screen
  // behind it and not the sheet.
  testWidgets('keeps the values it was opened with', (tester) async {
    final (device, client) = await pumpDevicePage(tester);
    await openSheet(tester);
    expect(inSheet(find.text('1.3.4')), findsWidgets);

    client.publish(const {'firmware_version': '1.4.0'});
    await settle(tester);

    expect(
      inSheet(find.text('1.4.0')),
      findsNothing,
      reason: 'the sheet followed a patch it was not built to follow',
    );
    expect(inSheet(find.text('1.3.4')), findsWidgets);
    expect(
      find.text('1.4.0'),
      findsWidgets,
      reason: 'the patch reached nothing at all, so the sheet proves nothing',
    );

    await closeDevice(tester, device);
  });

  // The guard on the button, and the control for everything above: with
  // nothing connected `_ConnectedContent` is not built at all, so there is no
  // sheet to open rather than an empty one.
  testWidgets('is not reachable with nothing connected', (tester) async {
    final (device, _) = await pumpDevicePage(tester, connected: false);

    expect(find.text(l10n.deviceFullInfo), findsNothing);
    // The control. `findsNothing` on its own is also satisfied by a page that
    // failed to build, or by the string being renamed - so this says the
    // screen is up and it is the *disconnected* one.
    expect(find.byType(DevicePageHeader), findsOneWidget);
    expect(find.byType(DeviceInfoCard), findsNothing);

    await closeDevice(tester, device);
  });

  // The header draws the button at 560 and above, and the page its card below
  // that, and the two used to decide from different widths: the header from
  // its own, the page from the window's. Beside the side bar the window is
  // wider than the page, so a page under 560 in a window over it had neither.
  // The space `Align` leaves on the left stands in for the bar; the window is
  // wide enough that it alone would say "wide" at every page width here.
  testWidgets('is reachable at every page width - from the header at 560 and '
      'above, from the card below it - however much wider the window is', (
    tester,
  ) async {
    sizeView(tester, const Size(1000, 2400));
    // Smaller text, for the actions row rather than for anything here: its
    // buttons turn horizontal at 170 each - a page about 558 wide - and in
    // the test font, whose every glyph is as wide as it is tall, the icon, its
    // gap and "Play Alert" then come to 176 in a 170 button. Either side of
    // 560 is where this case has to look.
    tester.platformDispatcher.textScaleFactorTestValue = .75;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final (device, client) = mountedDevice();
    Future<void> pumpAt(double width) async {
      await tester.pumpWidget(
        wrapWithDevice(
          Align(
            alignment: Alignment.centerRight,
            child: SizedBox(width: width, child: const DeviceTab()),
          ),
          device,
        ),
      );
      await settle(tester);
    }

    await pumpAt(360);
    client.arriveWithDevice();
    final fullInfo = find.text(l10n.deviceFullInfo);
    for (final width in <double>[360, 541, 559, 560, 620, 900]) {
      await pumpAt(width);
      final where = 'on a page $width wide in a window 1000 wide';
      expect(fullInfo, findsOneWidget, reason: where);
      final fromHeader = width >= 560;
      expect(
        find.descendant(of: find.byType(DevicePageHeader), matching: fullInfo),
        fromHeader ? findsOneWidget : findsNothing,
        reason: where,
      );
      expect(
        find.byType(DeviceInfoCard),
        fromHeader ? findsNothing : findsOneWidget,
        reason: where,
      );
    }

    await closeDevice(tester, device);
  });

  // The side bar animates its width, and the page is laid out at every frame
  // of that, hidden in the shell's stack or not: only a change of side is
  // worth building it again for. A page that is not built again hands on the
  // header it already had.
  testWidgets('is built again when its width crosses 560, and not at every '
      'width it is laid out at', (tester) async {
    sizeView(tester, const Size(1000, 1400));
    final (device, _) = mountedDevice();
    Future<DevicePageHeader> headerAt(double width) async {
      await tester.pumpWidget(
        wrapWithDevice(
          Align(
            alignment: Alignment.centerRight,
            child: SizedBox(width: width, child: const DeviceTab()),
          ),
          device,
        ),
      );
      await settle(tester);
      return tester.widget<DevicePageHeader>(find.byType(DevicePageHeader));
    }

    final at600 = await headerAt(600);
    expect(identical(await headerAt(640), at600), isTrue);
    expect(identical(await headerAt(540), at600), isFalse);

    await closeDevice(tester, device);
  });
}
