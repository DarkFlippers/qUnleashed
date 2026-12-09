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

import 'firmware_fixture.dart';

/// Installing the build that is already on the Flipper again. #614.
///
/// The firmware button says NO UPDATE and is disabled when the selected build
/// is the installed one, and that stays the answer most people came for. The
/// way past it is a link under the button, which asks first and then takes
/// the button's own path - a remote source for the selected channel, behind
/// the same start guard.
///
/// The second half is the notice. A build the Flipper already holds uploads
/// nothing, because the installer keeps every file whose md5 matches; the
/// user is told so, since the screen otherwise goes from "Checking files"
/// straight to starting the update.

typedef _Install = Future<UpdateState> Function({
  required FirmwareSource source,
  required FlipperClient client,
  required void Function(UpdateState) onState,
});

void main() {
  late DeviceController device;
  late FakeFlipperClient client;

  setUp(() {
    (device, client) = mountedDevice();
    client.arriveQuietly();
    addTearDown(() {
      // A process-wide singleton: a state left here disables the button in
      // the next case.
      FirmwareUpdateTracker.instance.clear(client.scopedDeviceId);
    });
  });

  /// The release build `unlshd-091` selected, and [installed] on the Flipper.
  Widget button({
    required _Install install,
    String installed = 'unlshd-091',
    FirmwareFetchState fetchState = FirmwareFetchState.ready,
  }) => wrapWithDevice(
    FirmwareUpdateButton(
      entry: unleashed,
      fetchState: fetchState,
      latestVersion: 'unlshd-091',
      deviceVersion: installed,
      deviceInfo: const {},
      selectedChannelId: 'release',
      selectedVariant: UnleashedVariant.base,
      client: client,
      install: install,
    ),
    device,
  );

  /// Counted rather than thrown: the button catches what an install throws
  /// and shows it as a failure, so a throw here would pass a case that
  /// installed when it should not have.
  var installs = 0;
  setUp(() => installs = 0);

  Future<UpdateState> neverCalled({
    required FirmwareSource source,
    required FlipperClient client,
    required void Function(UpdateState) onState,
  }) async {
    installs++;
    return const UpdateDone();
  }

  final link = find.text(l10n.fwuReinstall);

  group('the reinstall link', () {
    testWidgets('is offered under a disabled NO UPDATE', (tester) async {
      await tester.pumpWidget(button(install: neverCalled));
      await tester.pump();

      expect(find.text(l10n.fwuLabelNoUpdate.toUpperCase()), findsOneWidget);
      expect(
        tester.widget<ProgressButton>(find.byType(ProgressButton)).onPressed,
        isNull,
        reason: 'the main button keeps saying there is nothing to install',
      );
      expect(link, findsOneWidget);
      await closeDevice(tester, device);
    });

    testWidgets('is not offered when the selected build is newer', (
      tester,
    ) async {
      await tester.pumpWidget(
        button(install: neverCalled, installed: 'unlshd-090'),
      );
      await tester.pump();

      expect(find.text(l10n.fwuLabelUpdate.toUpperCase()), findsOneWidget);
      expect(link, findsNothing);
      await closeDevice(tester, device);
    });

    // The directory standing after a failed refresh may be arbitrarily old, so
    // the build the link would fetch need not be the one installed.
    testWidgets('is not offered after a refresh that failed', (tester) async {
      await tester.pumpWidget(
        button(install: neverCalled, fetchState: FirmwareFetchState.failed),
      );
      await tester.pump();

      expect(find.text(l10n.fwuLabelNoUpdate.toUpperCase()), findsOneWidget);
      expect(link, findsNothing);
      await closeDevice(tester, device);
    });

    testWidgets('asks first, and installs the selected build once told to', (
      tester,
    ) async {
      final sources = <FirmwareSource>[];
      await tester.pumpWidget(
        button(
          install:
              ({required source, required client, required onState}) async {
                sources.add(source);
                onState(const UpdateDone());
                return const UpdateDone();
              },
        ),
      );
      await tester.pump();

      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(find.text(l10n.fwuReinstallTitle('unlshd-091')), findsOneWidget);
      expect(sources, isEmpty, reason: 'nothing before the answer');

      await tester.tap(find.text(l10n.fwuReinstallConfirm));
      await tester.pumpAndSettle();

      expect(sources, hasLength(1));
      final source = sources.single;
      expect(source, isA<RemoteFirmwareSource>());
      source as RemoteFirmwareSource;
      expect(source.channelId, 'release');
      expect(source.variant, UnleashedVariant.base);
      await closeDevice(tester, device);
    });

    testWidgets('installs nothing when the question is cancelled', (
      tester,
    ) async {
      await tester.pumpWidget(button(install: neverCalled));
      await tester.pump();

      await tester.tap(link);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.commonCancel));
      await tester.pumpAndSettle();

      expect(installs, 0);
      expect(find.byType(QConfirmDialog), findsNothing);
      // And it can be asked again: the guard the question runs under was
      // released.
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(find.byType(QConfirmDialog), findsOneWidget);
      await tester.tap(find.text(l10n.commonCancel));
      await tester.pumpAndSettle();
      await closeDevice(tester, device);
    });

    // A desktop double click is one gesture: two presses in one frame. The
    // question runs inside the start guard, so the second is refused rather
    // than opening a second dialog behind the first.
    //
    // The handler is called directly, twice, because two `tester.tap`s do not
    // both arrive: the second misses the link once the first has pushed the
    // dialog, and a case built on it passed with the guard taken out.
    testWidgets('asks once for a double click', (tester) async {
      await tester.pumpWidget(button(install: neverCalled));
      await tester.pump();

      final press = tester
          .widget<TextButton>(
            find.ancestor(of: link, matching: find.byType(TextButton)),
          )
          .onPressed!;
      press();
      press();
      await tester.pumpAndSettle();

      expect(find.byType(QConfirmDialog), findsOneWidget);
      await tester.tap(find.text(l10n.commonCancel));
      await tester.pumpAndSettle();
      await closeDevice(tester, device);
    });
  });

  group('an install that uploads nothing', () {
    Future<void> installReporting(
      WidgetTester tester,
      UpdateStarting starting,
    ) async {
      await tester.pumpWidget(
        button(
          installed: 'unlshd-090',
          install:
              ({required source, required client, required onState}) async {
                onState(starting);
                onState(const UpdateDone());
                return const UpdateDone();
              },
        ),
      );
      await tester.pump();
      await tester.tap(find.byType(ProgressButton));
      await tester.pump();
      await tester.pump();
    }

    testWidgets('says the build was already on the Flipper', (tester) async {
      await installReporting(
        tester,
        const UpdateStarting(alreadyOnFlipper: true),
      );

      expect(find.text(l10n.fwuAlreadyOnFlipper), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await closeDevice(tester, device);
    });

    testWidgets('and says nothing when files went up', (tester) async {
      await installReporting(tester, const UpdateStarting());

      expect(find.text(l10n.fwuAlreadyOnFlipper), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await closeDevice(tester, device);
    });
  });
}
