import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/pages/devices/widgets/cards/usb_offer.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:qunleashed/services/localization/l10n.dart';
import 'package:qunleashed/services/same_flipper.dart';
import 'package:qunleashed/theme/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'link_cli_hold_test.dart' show FakeCliChannel, FakeCliClient;
import 'link_fixture.dart';

/// A Flipper that is connected over Bluetooth and plugged in as well. #769.
///
/// The app offers the cable, and does not take it: going over to it stops a
/// running emulation, and the cable may be in only to charge.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeCliClient client;
  late LinkService links;

  final radio = ble('b1', name: 'Flipper Kvarta');
  final cable = usb('COM3', serial: 'flip_Kvarta');

  /// Both settings at their defaults, so that what keeps the cable from being
  /// dialled is the Bluetooth link and not a switch.
  Future<void> start() async {
    SharedPreferences.setMockInitialValues(const {});
    await rewindDeviceSettings(usbAuto: true, bleAuto: true);
    links = linkServiceFor(client);
  }

  /// [radio] in front, with [on] plugged in beside it.
  Future<void> plugIn(FlipperDevice on, {FlipperDevice? over}) async {
    client.reportSessions([held(over ?? radio)]);
    client.present = [on];
    client.plugged();
    await settle();
  }

  setUp(() {
    client = FakeCliClient();
    addTearDown(() async => client.close());
  });

  group('a cable is the Flipper that Bluetooth knows', () {
    final byName = usb('1155:22336', name: 'Flipper Kvarta');
    final nameless = usb('COM3', name: 'USB Serial Device (COM3)');
    for (final (what, cable, bleName, same) in [
      ('by its serial number', usb('COM3', serial: 'flip_Kvarta'), null, true),
      ('in any case', usb('COM3', serial: 'FLIP_KVARTA'), null, true),
      // Android reports no serial number.
      ('by its product string', byName, null, true),
      (
        'by that when the serial number names nothing',
        usb('COM3', name: 'Flipper Kvarta', serial: 'flip_'),
        null,
        true,
      ),
      ('once the Flipper has said its name', byName, 'Kvarta', true),
      (
        'not when it is another',
        usb('COM3', serial: 'flip_Tango'),
        null,
        false,
      ),
      ('not when it says no name', nameless, null, false),
      ('not when neither says one', nameless, '', false),
    ]) {
      test(what, () {
        expect(isSameFlipperByName(cable, bleName ?? 'Flipper Kvarta'), same);
      });
    }
  });

  group('the offer', () {
    setUp(() async {
      await start();
      addTearDown(() => links.dispose());
    });

    test('is the cable of the Flipper in front, and dials nothing', () async {
      await plugIn(cable);

      expect(links.usbOffer?.key, 'usb:COM3');
      expect(client.dialled, isEmpty);
    });

    test('is not a cable of another Flipper', () async {
      await plugIn(usb('COM3', serial: 'flip_Tango'));

      expect(links.entries.where((row) => row.isUsb), hasLength(1));
      expect(links.cableBesideBluetooth, isNull);
      expect(links.usbOffer, isNull);
    });

    test('ends as soon as the cable is being opened', () async {
      await plugIn(cable);
      final park = client.parkConnect = Completer<FlipperDevice>();
      final connect = links.connect(links.usbOffer!);

      expect(links.cableBesideBluetooth, isNotNull);
      expect(links.usbOffer, isNull);
      park.complete(cable);
      await connect;
    });

    test('waits for a terminal that has lost its cable', () async {
      final channel = FakeCliChannel(cable);
      links.holdCli(channel, onChannel: (_) {}, onFailure: (_) {});
      client.cliThrows = StateError('no CLI');
      channel.die();
      await plugIn(cable);

      expect(links.cableBesideBluetooth, isNotNull);
      expect(links.usbOffer, isNull);
    });

    test('ends once the cable is in front', () async {
      await plugIn(cable);
      await links.connect(links.usbOffer!);
      client.reportSessions([held(radio, active: false), held(cable)]);
      await settle();

      expect(client.dialled, ['usb:COM3']);
      expect(links.cableBesideBluetooth, isNull);
      expect(links.usbOffer, isNull);
    });

    // The user had both, and chose Bluetooth. An install still asks.
    test('is not a cable the user left for Bluetooth', () async {
      await plugIn(cable);
      client.reportSessions([held(radio), held(cable, active: false)]);
      await settle();

      expect(links.usbOffer, isNull);
      expect(links.cableBesideBluetooth?.key, 'usb:COM3');
    });

    test('is not a cable the user disconnected', () async {
      await plugIn(cable);
      await links.disconnectDevice(cable, id: 'COM3', link: FlipperLink.usb);

      expect(links.usbOffer, isNull);
      expect(links.cableBesideBluetooth, isNotNull);
    });

    // The page says why with a hint of its own.
    test('is not a cable the app could not open', () async {
      client.connectThrows = StateError('port busy');
      client.present = [cable];
      client.plugged();
      await settle();
      expect(client.dialled, ['usb:COM3'], reason: 'premise: it was tried');
      client.reportSessions([held(radio)]);
      await settle();

      expect(links.cableBesideBluetooth, isNotNull);
      expect(links.usbOffer, isNull);
    });

    test('put away stays away until the cable is plugged in again', () async {
      // Used over USB before, so that the app still remembers the cable while
      // it is out.
      client.present = [cable];
      client.reportSessions([held(cable)]);
      await settle();
      await plugIn(cable);
      links.dismissUsbOffer();
      expect(links.usbOffer, isNull);
      expect(links.cableBesideBluetooth, isNotNull);

      client.plugged();
      await settle();
      expect(links.usbOffer, isNull, reason: 'the cable has not moved');

      client.present = const [];
      client.plugged();
      await settle();
      await plugIn(cable);
      expect(links.usbOffer, isNotNull);
    });
  });

  // The Flipper restarts at the end of an install, and a Bluetooth link that
  // stayed up behind the cable can be back before the cable is.
  group('an install over the cable', () {
    late bool ended;

    /// The wait reads nothing but the sessions, so no reconcile has to run.
    Future<void> tick() =>
        Future<void>.delayed(const Duration(milliseconds: 20));

    /// Has sent the Flipper to restart, with [behind] up over Bluetooth.
    Future<void> install({FlipperDevice? behind}) async {
      await start();
      addTearDown(() => links.dispose());
      client.present = [cable];
      client.reportSessions([
        held(cable),
        held(behind ?? radio, active: false),
      ]);
      await tick();
      ended = false;
      unawaited(links.awaitUsbReturn(cable).then((_) => ended = true));
    }

    Future<void> unplug(List<FlipperSessionInfo> left) async {
      client.present = const [];
      client.reportSessions(left);
      await tick();
    }

    test('ends when the Flipper is back over Bluetooth', () async {
      await install();
      await unplug([held(radio)]);
      expect(ended, isFalse, reason: 'that link is from before the restart');
      await unplug(const []);
      expect(ended, isFalse);

      client.reportSessions([held(radio)]);
      await tick();
      expect(ended, isTrue);
    });

    // The cable is offered then, like any other: nothing is switched without
    // a tap.
    test('leaves the cable to the offer then', () async {
      await install();
      await unplug(const []);
      await plugIn(cable);

      expect(ended, isTrue, reason: 'premise');
      expect(client.dialled, isNot(contains('usb:COM3')));
      expect(links.usbOffer, isNotNull);
    });

    test('does not end on another Flipper', () async {
      final other = ble('b2', name: 'Flipper Tango');
      await install(behind: other);
      await unplug(const []);
      client.reportSessions([held(other)]);
      await tick();

      expect(ended, isFalse);
    });

    // A Bluetooth link that dropped and came back while the cable still held:
    // the restart has not happened yet, and the link outlives the cable by a
    // moment when it does.
    test('does not end on a link that is back before the restart', () async {
      await install();
      client.reportSessions([held(cable)]);
      await tick();
      client.reportSessions([held(cable), held(radio, active: false)]);
      await tick();

      expect(ended, isFalse);
      await unplug([held(radio)]);
      expect(ended, isFalse);

      await unplug(const []);
      client.reportSessions([held(radio)]);
      await tick();
      expect(ended, isTrue);
    });
  });

  // `runAsync` and the read-then-dispose order are explained in
  // `auto_connect_hint_test.dart`.
  group('the card', () {
    int shown(String text) => find.text(text).evaluate().length;

    Future<void> show(WidgetTester tester) async {
      await tester.runAsync(() async {
        await start();
        await plugIn(cable);
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, const Color(0xFFCC241D)),
          home: Scaffold(body: UsbOfferCard(links: links)),
        ),
      );
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      links.dispose();
    }

    testWidgets('opens the cable', (tester) async {
      await show(tester);
      final found = shown(l10n.usbOfferTitle);
      await tester.tap(find.text(l10n.usbOfferSwitch));
      await tester.pump();
      final dialled = List.of(client.dialled);
      await close(tester);

      expect(found, 1);
      expect(dialled, ['usb:COM3']);
    });

    testWidgets('says why when the cable does not open', (tester) async {
      await show(tester);
      client.connectThrows = StateError('port busy');
      await tester.tap(find.text(l10n.usbOfferSwitch));
      await tester.pump();
      await tester.pump();
      final dialog = find.byType(Dialog).evaluate().length;
      await close(tester);

      expect(dialog, 1);
    });

    testWidgets('goes away while the app works, and comes back', (
      tester,
    ) async {
      await show(tester);
      final before = shown(l10n.usbOfferTitle);
      final done = Completer<void>();
      final work = client.activity.run(
        FlipperWork.fileTransfer,
        () => done.future,
      );
      await tester.pump();
      await tester.pump();
      final during = shown(l10n.usbOfferTitle);
      done.complete();
      await work;
      await tester.pump();
      await tester.pump();
      final after = shown(l10n.usbOfferTitle);
      await close(tester);

      expect([before, during, after], [1, 0, 1]);
    });

    testWidgets('goes away when dismissed', (tester) async {
      await show(tester);
      await tester.tap(find.text(l10n.permissionDismiss));
      await tester.pump();
      final found = shown(l10n.usbOfferTitle);
      final dialled = List.of(client.dialled);
      await close(tester);

      expect(found, 0);
      expect(dialled, isEmpty);
    });
  });
}
