import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime, File;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/components/progress_button.dart';
import 'package:qunleashed/pages/devices/controllers/device.dart';
import 'package:qunleashed/pages/devices/firmware/directory.dart';
import 'package:qunleashed/pages/devices/firmware/source.dart';
import 'package:qunleashed/pages/devices/firmware/update_state.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_card.dart';
import 'package:qunleashed/pages/devices/widgets/firmware_update_button.dart';

import 'firmware_fixture.dart';

/// The coloured surfaces of the firmware carousel - the firmware's name, the
/// update button's border and label, and the progress bar in it - take their
/// colour from the selected theme, not from the firmware entry's own colours.
///
/// The entry's colour is what the theme resolves its accent *from* when the
/// theme mode is Firmware, but it is not what the widgets read. A theme
/// seeded with a colour that is neither firmware's shows the difference: the
/// name has always been the theme's, while the button read the entry's - two
/// colours on one card, and a progress bar agreeing with whichever of the two
/// the firmware happened to bring.
///
/// The entry under test is Official firmware, whose orange is neither of the
/// two firmwares' reds, so a button reading `entry.colors.primary` cannot
/// pass by coincidence.
const Color _themeAccent = Color(0xFF9C27B0);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DeviceController device;
  late FakeFlipperClient client;

  setUp(() {
    resetFirmwareState();
    (device, client) = mountedDevice();
  });

  /// A [FirmwareUpdateButton] on the Official firmware, in the state that
  /// takes the button's actionable colour: connected, a version to compare,
  /// and a newer one on the selected channel.
  Widget button({
    Future<UpdateState> Function({
      required FirmwareSource source,
      required FlipperClient client,
      required void Function(UpdateState) onState,
    })?
    install,
  }) => wrapWithDevice(
    FirmwareUpdateButton(
      entry: official,
      fetchState: FirmwareFetchState.ready,
      latestVersion: '1.0.0',
      deviceVersion: '0.9.0',
      deviceInfo: const {},
      selectedChannelId: 'release',
      selectedVariant: UnleashedVariant.base,
      client: client,
      install: install,
    ),
    device,
    seed: _themeAccent,
  );

  ProgressButton progress(WidgetTester tester) =>
      tester.widget<ProgressButton>(find.byType(ProgressButton));

  // The name was never the bug - it reads `context.appColors.accent` like
  // every other surface on the card - but it is the other half of the claim,
  // and the one thing that made the button's colour stand out: the name was
  // already the theme's when the button was not.
  testWidgets('the firmware name takes its colour from the theme', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrapWithDevice(
        FirmwareCard(deviceVersion: '0.9.0', deviceInfo: const {}),
        device,
        seed: _themeAccent,
      ),
    );
    await tester.pump();

    // The carousel's PageView builds the neighbouring slides too, so the
    // name is found more than once; any of them is coloured from the accent.
    final name = tester.widget<Text>(find.text(unleashed.name).first);
    expect(name.style?.color, _themeAccent);

    await closeDevice(tester, device);
  });

  testWidgets('the update button takes its colour from the theme, not the '
      'entry', (tester) async {
    client.arriveQuietly();

    await tester.pumpWidget(button());
    await tester.pump();

    expect(
      progress(tester).color,
      _themeAccent,
      reason: "the theme's accent, not Official firmware's orange",
    );
    expect(progress(tester).color, isNot(official.colors.primary));

    await closeDevice(tester, device);
  });

  // The progress bar is what the user watches, and the one surface whose
  // colour moves while the flash runs: it takes `state.color`, which is the
  // button's actionable colour - the theme's accent like everything else on
  // the card.
  testWidgets('the progress bar takes its colour from the theme, not the '
      'entry', (tester) async {
    client.arriveQuietly();
    final gate = Completer<void>();

    await tester.pumpWidget(
      button(
        install: ({required source, required client, required onState}) async {
          onState(const UpdateDownloading(0.4));
          await gate.future;
          return const UpdateDone();
        },
      ),
    );
    await tester.pump();

    await tester.tap(find.byType(ProgressButton));
    await tester.pump();
    await tester.pump();

    final bar = progress(tester);
    expect(
      bar.progressColor,
      _themeAccent,
      reason: 'the bar the flash fills takes the theme, not the entry',
    );
    expect(bar.color, _themeAccent);

    await closeDevice(tester, device);
  });
}
