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
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/localization/l10n.dart';

import 'firmware_fixture.dart';
import 'kept_lines.dart';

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
      FirmwareUpdateTracker.instance.clear((
        deviceId: client.scopedDeviceId,
        uid: null,
      ));
    });
  });

  /// The release build `unlshd-091` selected, and [installed] on the Flipper.
  ///
  /// Taken off the screen when [shown] is set and goes false - the dialog it
  /// opened stays, because it is on the navigator above.
  Widget button({
    required _Install install,
    String installed = 'unlshd-091',
    FirmwareFetchState fetchState = FirmwareFetchState.ready,
    ValueNotifier<bool>? shown,
  }) {
    final button = FirmwareUpdateButton(
      entry: unleashed,
      fetchState: fetchState,
      latestVersion: 'unlshd-091',
      deviceVersion: installed,
      deviceInfo: const {},
      selectedChannelId: 'release',
      selectedVariant: UnleashedVariant.base,
      client: client,
      links: LinkService.instance,
      install: install,
    );
    return wrapWithDevice(
      shown == null
          ? button
          : ValueListenableBuilder<bool>(
              valueListenable: shown,
              builder: (_, on, _) => on ? button : const SizedBox(),
            ),
      device,
    );
  }

  /// Counted rather than thrown: the button catches what an install throws
  /// and shows it as a failure, so a throw here would pass a case that
  /// installed when it should not have. Only as good as the `installs` a case
  /// checks.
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
      // There is a version to show, so this is not #627's state: it says the
      // check failed, and offers no file in place of the update it shows.
      expect(find.text(l10n.fwuDescCantCheck), findsOneWidget);
      expect(find.text(l10n.fwuInstallFromFile), findsNothing);
      await closeDevice(tester, device);
    });

    // A refresh that met a feed it cannot read is not the server failing to
    // answer, and saying so would send the user after their connection.
    testWidgets('is not offered over a feed that could not be read, which '
        'says so', (tester) async {
      await tester.pumpWidget(
        button(install: neverCalled, fetchState: FirmwareFetchState.unreadable),
      );
      await tester.pump();

      expect(find.text(l10n.fwuLabelNoUpdate.toUpperCase()), findsOneWidget);
      expect(link, findsNothing);
      expect(find.text(l10n.fwuDescServerUnreadable), findsOneWidget);
      expect(find.text(l10n.fwuDescCantCheck), findsNothing);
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

    // The question runs inside the start guard, so the guard holds for as
    // long as it is open, and a second press is refused rather than opening a
    // second dialog behind the first.
    //
    // No real gesture delivers two presses: the navigator absorbs pointers
    // until the dialog has built, and its barrier covers the link after. Which
    // is also why two `tester.tap`s cannot test this - a case built on them
    // passes with the guard taken out - and the handler is called directly.
    testWidgets('asks once when pressed twice', (tester) async {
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
      expect(installs, 0);
      await closeDevice(tester, device);
    });

    // A device switch rebuilds the page under an open dialog. The answer then
    // arrives at a button that is gone, and starting from there would install
    // onto whatever the page shows next.
    testWidgets('installs nothing when the button has gone by the answer', (
      tester,
    ) async {
      recordKeptLines();
      final shown = ValueNotifier(true);
      addTearDown(shown.dispose);
      await tester.pumpWidget(button(install: neverCalled, shown: shown));
      await tester.pump();

      await tester.tap(link);
      await tester.pumpAndSettle();
      shown.value = false;
      await tester.pump();
      await tester.tap(find.text(l10n.fwuReinstallConfirm));
      await tester.pumpAndSettle();

      expect(installs, 0);
      expect(keptAbout('nothing was installed'), hasLength(1));
      expect(tester.takeException(), isNull);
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

    // The install outlives its button - a device switch while files are
    // checked, or going over to the cable first (#769) - and a notice raised
    // on the context it left behind throws inside the installer, which reports
    // it as a failed update.
    testWidgets('and says so after its button has gone', (tester) async {
      final shown = ValueNotifier(true);
      addTearDown(shown.dispose);
      final checked = Completer<void>();
      Object? thrown;
      await tester.pumpWidget(
        button(
          installed: 'unlshd-090',
          shown: shown,
          install:
              ({required source, required client, required onState}) async {
                await checked.future;
                try {
                  onState(const UpdateStarting(alreadyOnFlipper: true));
                } catch (e) {
                  thrown = e;
                }
                return const UpdateDone();
              },
        ),
      );
      await tester.pump();
      await tester.tap(find.byType(ProgressButton));
      await tester.pump();

      shown.value = false;
      await tester.pump();
      checked.complete();
      await tester.pump();

      expect(thrown, isNull);
      expect(find.text(l10n.fwuAlreadyOnFlipper), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await closeDevice(tester, device);
    });
  });
}
