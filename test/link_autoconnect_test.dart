import 'dart:async';
import 'dart:convert';

import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/connection/device_settings.dart';
import 'package:qunleashed/services/connection/known_devices.dart';
import 'package:qunleashed/services/connection/link_service.dart';
import 'package:qunleashed/services/flipper_activity.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'known_device_ids.dart';
import 'link_fixture.dart';
import 'sentry_capture.dart';
import 'telemetry_sinks.dart';

// When the app dials a Flipper nobody asked it to.
//
// This is the other half of `_reconcile` from `link_entries_test.dart`: what
// the service does on its own rather than what it shows. Five pieces of state
// decide it between them — whether a link is being *held*, whether the user
// let one go, whether this device has already been tried, whether BLE has
// been tried at all, and the two settings — and none of it was tested.
//
// The rule the code states, and the one worth keeping: a Flipper the app is
// holding comes back whatever the setting says, because the user asked for
// that link and never let it go. The setting only decides whether the app
// forms that intent by itself when a cable appears.
//
// Plain comments, not a doc comment: this describes the file, and the stub it
// used to sit above was replaced by `fake_device.dart`'s `FakeDiscovered` in
// #468.

FlipperSessionInfo connected(FlipperDevice device) => FlipperSessionInfo(
  device: device,
  connected: true,
  connecting: false,
  active: true,
);

/// A dial in flight, as flipperlib reports it before the link is up: the
/// session opens `connecting` and `_emitConnecting` emits it, so a real
/// connect is always this and then [connected].
FlipperSessionInfo connecting(FlipperDevice device) => FlipperSessionInfo(
  device: device,
  connected: false,
  connecting: true,
  active: true,
);

/// The feed from [LinkFeedFake], plus a dial a case can watch, refuse or hold
/// in flight, and Bluetooth waits a case answers.
class FakeDialClient with LinkFeedFake {
  /// Every dial attempt, in order, as `usb:id` or `ble:id`.
  final dialled = <String>[];

  /// Told of each cable dial as it is made.
  void Function()? onDial;

  /// Raised by the next `connect`, so a failed attempt can be watched. On
  /// the USB side it also emits the sessions it would in production, which
  /// schedules a reconcile - so a case that sets this gets one more pass than
  /// the plug count suggests. Set by `auto_connect_hint_test.dart` too, which
  /// imports this fake.
  Object? connectThrows;

  /// When set, `connect` hands this back instead of answering - so a case can
  /// press Disconnect while the dial is still in flight, which is the only way
  /// to reach the cancel path, or plug a cable in that calls it off.
  Completer<FlipperDevice>? parkConnect;

  /// The parked Bluetooth dial, which `disconnectDevice` aborts.
  Completer<FlipperDevice>? _bleInFlight;

  /// What [isConnecting] answers: a connect in flight that the service did
  /// not start, which makes the reconcile stand back.
  bool connecting = false;

  @override
  bool get isConnecting => connecting;

  @override
  Future<FlipperDevice> connect(FlipperDevice device) async {
    dialled.add('usb:${device.id}');
    onDial?.call();
    final park = parkConnect;
    if (park != null) return park.future;
    if (connectThrows != null) {
      // Faithful to flipperlib: a refused connect drops the session and
      // emits, and that emission is what schedules the next reconcile
      // (`establishLocked` -> `_dropSessionLocked`, then
      // `LinkService._onSessions`). Without it a test can reach a second
      // reconcile only by replugging, which is not the trigger production
      // uses. Not done on the BLE side, whose refusal stays emissionless -
      // the asymmetry is deliberate rather than considered.
      reportSessions(sessions);
      throw connectThrows!;
    }
    return device;
  }

  @override
  Future<FlipperDevice> dialBleAddress(String address) async {
    dialled.add('ble:$address');
    // Honours [parkConnect] like `connect` does, and it has to: the remembered
    // dial is the one path that reaches `_autoDial`'s catch on a cancel, so a
    // case cannot press Disconnect mid-dial without it.
    final park = parkConnect;
    if (park != null) {
      _bleInFlight = park;
      return park.future;
    }
    if (connectThrows != null) throw connectThrows!;
    return ble(address);
  }

  /// How many of the next waits find their Flipper at once. One by default,
  /// which is the launch every case written before the wait existed assumed:
  /// the remembered Flipper is in range, and is dialled once. A wait past
  /// these is parked until a case answers it through [waits].
  int waitsInRange = 1;

  /// Every wait asked for, in order.
  final waits = <FakeWait>[];

  @override
  FlipperBleWait waitForBleAddress(
    String address, {
    Duration rearm = FlipperClient.bleWaitRearm,
    Duration attempt = FlipperClient.bleWaitAttempt,
    Duration gap = FlipperClient.bleWaitGap,
  }) {
    final wait = FakeWait(address);
    waits.add(wait);
    if (waitsInRange > 0) {
      waitsInRange--;
      // A turn later, as a real one answers: never inside the reconcile that
      // asked for it.
      unawaited(Future<void>(() => wait.answer(true)));
    }
    return wait;
  }

  /// Every `disconnectDevice`, as `link:id`.
  final disconnects = <String>[];

  /// Ends a parked Bluetooth dial the way flipperlib's abort does - its
  /// session dropped, its connect failed - and then waits a turn, as the
  /// serialized teardown does.
  @override
  Future<void> disconnectDevice(String id, {FlipperLink? link}) async {
    disconnects.add('${link?.name}:$id');
    final dial = _bleInFlight;
    if (link == FlipperLink.ble && dial != null && !dial.isCompleted) {
      reportSessions([
        for (final s in sessions)
          if (s.device.id != id) s,
      ]);
      dial.completeError(StateError('BLE connect aborted'));
    }
    await Future<void>.delayed(Duration.zero);
  }
}

/// A wait the case answers. `implements` rather than the real class, whose
/// constructor is flipperlib's own; the service reads only what is here.
class FakeWait implements FlipperBleWait {
  FakeWait(this.id);

  @override
  final String id;

  final _found = Completer<bool>();
  var _cancelled = false;

  @override
  Future<bool> get found => _found.future;

  @override
  bool get isCancelled => _cancelled;

  @override
  final ValueNotifier<bool> radioOn = ValueNotifier<bool>(true);

  /// Whether it is still waiting: neither answered nor called off.
  bool get open => !_found.isCompleted;

  /// Called off, but still letting go of the address, the way a real one is
  /// until the platform's disconnect returns: [found] stays open until the
  /// case answers it.
  bool letsGoSlowly = false;

  void answer(bool inRange) {
    if (!_found.isCompleted) _found.complete(inRange);
  }

  @override
  Future<void> cancel() {
    _cancelled = true;
    if (!letsGoSlowly) answer(false);
    return found;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeDialClient client;
  late LinkService links;

  /// Builds a service with [usbAuto] and [bleAuto] in force, through
  /// [rewindDeviceSettings], which says why it takes more than seeding the
  /// preferences.
  ///
  /// [stored] goes on disk as `known_devices_v1` before the service exists,
  /// for the cases that need a remembered device the service *read* rather
  /// than one handed to [KnownDevicesStore.remember] afterwards. The service
  /// loads the store itself from [LinkService.start], so seeding here is what
  /// drives the whole chain: disk, `_load`, `lastDevice`, `_autoDial`.
  ///
  /// That load is not awaited - it is `load().whenComplete(...)` - so what
  /// makes a seeded store observable is the [settle] the case does next, not
  /// this helper returning.
  Future<LinkService> serviceWith({
    bool usbAuto = false,
    bool bleAuto = false,
    List<Map<String, Object>> stored = const [],
  }) async {
    SharedPreferences.setMockInitialValues({
      if (stored.isNotEmpty) 'known_devices_v1': jsonEncode(stored),
    });
    await rewindDeviceSettings(usbAuto: usbAuto, bleAuto: bleAuto);

    // No emptying of the store by hand: `test/flutter_test_config.dart` rewinds
    // it before every case, which is also what lets [stored] be read at all -
    // `load()` memoises, so a load spent here would have been the only one.
    // #452
    final service = linkServiceFor(client);
    addTearDown(service.dispose);
    return service;
  }

  setUp(() {
    client = FakeDialClient();
    addTearDown(() async => client.close());
  });

  // A case that listens for the hand-over leaves a handler on a channel every
  // case shares.
  tearDown(() => usbHandOverChannel.setMethodCallHandler(null));

  /// What MainActivity sends when Android hands the app the cable on [node].
  Future<void> handOver(String node) async {
    final message = const StandardMethodCodec().encodeMethodCall(
      MethodCall('attached', node),
    );
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(usbHandOverChannel.name, message, (_) {});
  }

  // What a reconnect reports, which for a while was nothing.
  //
  // `traced('device.connect')` sits inside `LinkService.connect()`, and both
  // auto paths bypass it - `_autoConnect` calls `_open` directly and the BLE
  // branch calls the client. So no automatic link produced a transaction at
  // all, including the BLE one that is on by default. A local build found it:
  // a session that had plainly connected had four spans in Sentry and not one
  // of them was a connect.
  group('what an automatic link reports', () {
    test('a cable dialled by itself is one device.connect.auto', () async {
      final sent = await captureTransactions();
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];

      client.plugged();
      await settle();
      await Sentry.close();

      final connects = sent.where((t) => t.name == 'device.connect.auto');
      expect(connects, hasLength(1));
      expect(connects.single.status, 'ok');
      // The one fact that splits "it took ages to connect", and the reason
      // this is a separate name from the manual `device.connect` rather than a
      // note on it: a link the app formed by itself is a different operation.
      expect(connects.single.data['link'], 'usb');
      expect(connects.single.data['trigger'], 'plugged in');
    });

    test('the remembered Flipper reports the same operation', () async {
      // The branch that is on by default, and the one whose `link` note is
      // hand-written rather than read off the device - `last` is a
      // `KnownDevice` and carries no link - so it is the one that can drift
      // from the USB branch's without anything noticing.
      final sent = await captureTransactions();
      links = await serviceWith(bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));

      client.plugged();
      await settle();
      await Sentry.close();

      final connects = sent.where((t) => t.name == 'device.connect.auto');
      expect(connects, hasLength(1));
      expect(connects.single.status, 'ok');
      expect(connects.single.data['link'], 'ble');
      expect(connects.single.data['trigger'], 'remembered');
      expect(client.dialled, ['ble:b1']);
    });

    // A cancel is swallowed on purpose - it is not a fault - and that is
    // exactly what made it a lie here: `_open` returned normally, so the span
    // read `ok` and carried the whole duration of an attempt the user gave up
    // on. Attempts are given up on *because* they are hanging, so every one of
    // them landed in the tail of the distribution this operation exists to
    // measure. `TraceScope.failed` is the mechanism for an operation that did
    // not do what was asked without raising.
    test('a dial the user gives up on is not a connect that worked', () async {
      final sent = await captureTransactions();
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];
      final park = client.parkConnect = Completer<FlipperDevice>();

      client.plugged();
      await settle();
      // Pressed while it is still dialling, which is what makes this a cancel
      // rather than a disconnect.
      final pressed = links.disconnectDevice(
        usb('A'),
        id: 'A',
        link: FlipperLink.usb,
      );
      park.completeError(StateError('aborted'));
      await pressed;
      await settle(forReconcile: false);
      await Sentry.close();

      final connects = sent.where((t) => t.name == 'device.connect.auto');
      expect(connects, hasLength(1));
      // `cancelled` (499) and not `internal_error` (500), which is what this
      // asserted first: an alert on a connect that broke an invariant must not
      // fire because somebody changed their mind. Not `ok` either - the dial
      // did not happen, so its duration stays out of the success numbers.
      expect(connects.single.status, 'cancelled');
      expect(connects.single.data['failure'], 'cancelled');
    });

    test('a dial that fails is reported failed, not dropped', () async {
      // `traced` goes inside the `try`, so the catch that records the failure
      // still runs - and the span still carries the error. Putting `traced`
      // around the catch instead would report every failed reconnect as `ok`,
      // which is worse than not tracing it.
      final sent = await captureTransactions();
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];
      client.connectThrows = StateError('port busy');

      client.plugged();
      await settle();
      await Sentry.close();

      final connects = sent.where((t) => t.name == 'device.connect.auto');
      expect(connects, hasLength(1));
      // The exact status, not `isNot('ok')`: a span with no status at all
      // would pass that, and an unfilterable transaction is the thing this is
      // meant to rule out.
      expect(connects.single.status, 'internal_error');
      expect(client.dialled, [
        'usb:A',
      ], reason: 'and the existing behaviour is unchanged');
    });
  });

  // What the automatic paths hand ADR 0013 §2's counter, which the metric's
  // own test cannot see: it drives the hook directly, so every derivation at a
  // call site - the transport, the attempt, and whether a cancel reports at
  // all - is invisible to it. Deleting the whole `reportConnectFailure` block
  // from `_autoDial` left the entire suite green before this group.
  group('what a failed automatic link counts', () {
    late List<String> counted;

    setUp(() => counted = recordConnectFailures());

    test(
      'a remembered dial that failed is one auto attempt over ble',
      () async {
        links = await serviceWith(bleAuto: true);
        await KnownDevicesStore.instance.remember(ble('b1'));
        client.connectThrows = StateError('connection timed out');

        client.plugged();
        await settle();

        expect(counted, ['auto/ble/deviceUnreachable']);
      },
    );

    test('a cable the app dialled and lost is one auto attempt over usb', () async {
      // The other derivation, and the pair is the point: `_autoDial` reads the
      // transport off the enum it was handed, not off the device, because a
      // `KnownDevice` carries no link. Inverting it mislabels every automatic
      // failure, and the dimension it mislabels is the one the whole analysis
      // splits on.
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];
      client.connectThrows = StateError('port busy');

      client.plugged();
      await settle();

      expect(counted, ['auto/usb/unknown']);
    });

    test('a remembered dial the user calls off counts nowhere', () async {
      // The regression this group exists for: the remembered dial sets no
      // activity, so the abort reaches its catch like any other failure and
      // filed an issue per cancel. `LinkService._reportAutoFailure` has the
      // mechanism and ADR 0013 the decision.
      links = await serviceWith(bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.parkConnect = Completer<FlipperDevice>();

      client.plugged();
      await settle();
      // The fake aborts the parked dial, with flipperlib's own words.
      await links.disconnectDevice(ble('b1'), id: 'b1', link: FlipperLink.ble);
      await settle();

      expect(counted, isEmpty);
    });
  });

  group('a cable nobody asked about', () {
    test('is not dialled while the setting is off', () async {
      links = await serviceWith(usbAuto: false);
      client.present = [usb('A')];

      client.plugged();
      await settle();

      expect(client.dialled, isEmpty);
    });

    test('is dialled once while the setting is on', () async {
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];

      client.plugged();
      await settle();

      expect(client.dialled, ['usb:A']);
    });

    // One attempt per appearance. A Flipper that refuses the link would
    // otherwise be retried on every reconcile, and a reconcile is scheduled
    // by the events a failed connect itself produces.
    test('is not dialled again after a failure', () async {
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];
      client.connectThrows = StateError('port busy');

      client.plugged();
      await settle();
      client.plugged();
      await settle();

      expect(client.dialled, ['usb:A']);
    });

    test('is dialled again once it has been unplugged and put back', () async {
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];
      client.connectThrows = StateError('port busy');
      client.plugged();
      await settle();

      client.present = const [];
      client.plugged();
      await settle();

      client.present = [usb('A')];
      client.plugged();
      await settle();

      expect(client.dialled, ['usb:A', 'usb:A']);
    });
  });

  // Android with the app running: the attach broadcast starts a dial, which
  // asks for the USB permission itself, while Android asks "Open
  // qUnleashed?". Confirming grants the permission without answering the
  // dial's own request. flipperlib's gate notices the grant while the dial is
  // still waiting; this covers a dial that had already ended, after which the
  // cable, still in, was never tried again. `MainActivity` now reports the
  // confirmation, naming the device node - which off Android, and so for
  // these fakes, is the id.
  group('a cable Android hands over', () {
    // What a dial that waited out the session's deadline throws.
    const unanswered = FlipperUsbOpenUnansweredError(
      'A',
      Duration(seconds: 90),
    );

    // The dial on attach, failed. Settled twice: the failed dial reports
    // sessions, which schedules one more reconcile, and left pending that
    // reconcile would do a redial without the hand-over scheduling one.
    Future<void> failedOnAttach() async {
      links = await serviceWith(usbAuto: true);
      listenForUsbHandOver(links);
      client.present = [usb('A')];
      client.connectThrows = unanswered;
      client.plugged();
      await settle();
      await settle();
      expect(client.dialled, [
        'usb:A',
      ], reason: 'premise: the dial failed and nothing dials it again alone');
      client.connectThrows = null;
    }

    test('is dialled again after the dial on attach gave up', () async {
      await failedOnAttach();

      await handOver('A');
      await settle();

      expect(client.dialled, ['usb:A', 'usb:A']);
    });

    // Android's dialog is not only for a Flipper's serial port: the device
    // filter also matches the DFU bootloader and every other Flipper plugged
    // in, and confirming one of those says nothing about a cable that failed.
    test('leaves a cable it did not name alone', () async {
      await failedOnAttach();

      await handOver('B');
      await settle();

      expect(client.dialled, ['usb:A']);
    });

    test('is not dialled twice while it is already up', () async {
      links = await serviceWith(usbAuto: true);
      listenForUsbHandOver(links);
      client.present = [usb('A')];
      client.plugged();
      await settle();
      client.reportSessions([connected(usb('A'))]);
      await settle();

      await handOver('A');
      await settle();

      expect(client.dialled, ['usb:A']);
    });
  });

  // The remembered dial is awaited inside the reconcile, so a cable plugged in
  // meanwhile was not seen until it ended - up to the 30 s
  // `connectBleAddress` bound, with a Flipper on the cable doing nothing for
  // all of it. Found on a phone: plug in with the app just opened, confirm
  // Android's dialog, and nothing for 30 s. The dial now runs only once the
  // wait has found the Flipper (#529), and stalls when it leaves range again
  // or its PIN prompt is up; these cases park it there.
  group('a cable plugged in during the remembered dial', () {
    /// The remembered dial that [start] sets off, parked where a stalled dial
    /// keeps it, and - unless [underWay] is false - reported
    /// `connecting`, as flipperlib does once the platform connect has started.
    /// Returns the park, for the cases that end the dial themselves.
    Future<Completer<FlipperDevice>> parkRemembered(
      Future<void> Function() start, {
      bool underWay = true,
    }) async {
      final park = client.parkConnect = Completer<FlipperDevice>();
      await start();
      await settle();
      expect(
        client.dialled.last,
        'ble:b1',
        reason: 'premise: the remembered dial is under way',
      );
      client.parkConnect = null;
      if (underWay) {
        client.reportSessions([connecting(ble('b1'))]);
        // Settled, so the yield this report sets off is over before the case
        // plugs anything in. Left running, it read the cable the case adds
        // next, and every case passed on that yield whatever trigger it
        // named - which is how a mutation removing the USB event's trigger
        // once survived.
        await settle();
      }
      return park;
    }

    /// The remembered dial at launch, with no cable in.
    Future<Completer<FlipperDevice>> dialling({
      bool usbAuto = true,
      bool underWay = true,
    }) async {
      links = await serviceWith(usbAuto: usbAuto, bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      return parkRemembered(() async => client.plugged(), underWay: underWay);
    }

    /// Ends a dial nothing called off, the way its 30 s bound does.
    Future<void> timedOut(Completer<FlipperDevice> park) async {
      client.reportSessions(const []);
      park.completeError(StateError('BLE connect timed out'));
      await settle();
    }

    test('calls the dial off, and the cable is dialled', () async {
      await dialling();

      client.present = [usb('A')];
      client.plugged();
      await settle();
      await settle();

      expect(client.disconnects, ['ble:b1']);
      expect(client.dialled, ['ble:b1', 'usb:A']);
      expect(
        links.autoConnectFailure,
        isNull,
        reason: 'a cable took its place; nothing failed to connect',
      );
      // And the cancel was this dial's only: the user's next try at the same
      // Flipper fails out loud.
      client.connectThrows = StateError('out of range');
      final entry = links.entries.firstWhere((e) => e.key == 'ble:b1');
      await expectLater(links.connect(entry), throwsStateError);
    });

    // An install over USB waits for its Flipper to come back on the cable,
    // and the app may dial it over Bluetooth meanwhile. #750.
    test('calls the dial off during a firmware install too', () async {
      final install = Completer<void>();
      final running = client.activity.run(
        FlipperWork.firmwareUpdate,
        () => install.future,
      );
      await dialling();

      client.present = [usb('A')];
      client.plugged();
      await settle();
      await settle();

      expect(client.disconnects, ['ble:b1']);
      expect(client.dialled, ['ble:b1', 'usb:A']);
      install.complete();
      await running;
    });

    // The reconcile that would see it go is the one awaiting the dial.
    test('calls it off for a failed cable plugged in again', () async {
      links = await serviceWith(usbAuto: true, bleAuto: false);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.present = [usb('A')];
      client.connectThrows = StateError('port busy');
      client.plugged();
      await settle();
      await settle();
      expect(client.dialled, ['usb:A'], reason: 'premise: the cable failed');
      client.connectThrows = null;
      await parkRemembered(
        () => DeviceSettings.instance.setAutoConnectBle(true),
      );

      client.present = const [];
      client.plugged();
      await settle();
      client.present = [usb('A')];
      client.plugged();
      await settle();
      expect(client.disconnects, ['ble:b1']);
      await settle();

      expect(client.dialled, ['usb:A', 'ble:b1', 'usb:A']);
    });

    test('calls the dial off when Android hands the cable over', () async {
      await dialling();
      listenForUsbHandOver(links);

      client.present = [usb('A')];
      await handOver('A');
      await settle();

      expect(client.disconnects, ['ble:b1']);
      await settle();
    });

    // flipperlib aborts only a platform connect that has started. Before that
    // - waiting for the phone's radio, settling it after a scan - the abort
    // does nothing, and the dial would go on with its failure taken for a
    // cancel, or connect and keep the cable out.
    test('waits for the dial to reach the radio', () async {
      await dialling(underWay: false);

      client.present = [usb('A')];
      client.plugged();
      await settle();
      expect(client.disconnects, isEmpty, reason: 'nothing to abort yet');

      client.reportSessions([connecting(ble('b1'))]);
      await settle();

      expect(client.disconnects, ['ble:b1']);
      await settle();
    });

    // On Android the cable is dialled before anyone answers its permission
    // dialog, so the cable that won can still be refused. The dial it called
    // off was not refused: it adds nothing to the refusal count.
    test('gives the remembered Flipper back when the cable fails', () async {
      await dialling();
      // Still in range: the wait the reconcile starts after the cable failed
      // finds it again, the way the first one did.
      client.waitsInRange = 1;

      client.present = [usb('A')];
      client.connectThrows = FlipperUsbPermissionDeniedError();
      client.plugged();
      await settle();
      await settle();
      await settle();

      expect(client.dialled, ['ble:b1', 'usb:A', 'ble:b1']);
    });

    test('leaves the dial alone with the setting off', () async {
      final park = await dialling(usbAuto: false);

      client.present = [usb('A')];
      client.plugged();
      await settle();
      expect(client.disconnects, isEmpty);

      await timedOut(park);
      expect(links.autoConnectFailure?.key, 'ble:b1');
    });

    test('leaves the dial alone while auto-connect is suspended', () async {
      final park = await dialling();
      links.suspended = true;

      client.present = [usb('A')];
      client.plugged();
      await settle();

      expect(client.disconnects, isEmpty);
      await timedOut(park);
    });

    // Calling Bluetooth off for a cable the USB tier will not dial again
    // leaves no way in at all.
    test('leaves the dial alone for a cable that already failed', () async {
      links = await serviceWith(usbAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.present = [usb('A')];
      client.connectThrows = StateError('port busy');
      client.plugged();
      await settle();
      await settle();
      expect(client.dialled, ['usb:A'], reason: 'premise: the cable failed');
      // Bluetooth, the way in that is left.
      final park = await parkRemembered(
        () => DeviceSettings.instance.setAutoConnectBle(true),
      );

      client.plugged();
      await settle();

      expect(client.disconnects, isEmpty);
      await timedOut(park);
      expect(links.autoConnectFailure?.key, 'ble:b1');
    });

    // The rule `a Bluetooth link the app is holding` states for a cable
    // plugged in to charge, here for a link the remembered dial formed.
    test('leaves a Bluetooth link that came up alone', () async {
      links = await serviceWith(usbAuto: true, bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.plugged();
      await settle();
      client.reportSessions([connected(ble('b1'))]);
      await settle();

      client.present = [usb('A')];
      client.plugged();
      await settle();

      expect(client.disconnects, isEmpty);
      expect(client.dialled, ['ble:b1']);
    });
  });

  // flipperlib brings a dropped Bluetooth session back by itself, and while it
  // does the client is connecting, which a reconcile stands back for: a
  // cable plugged in after a drop waited out the whole attempt before it was
  // looked at. It calls the reconnect off instead, as it does the remembered
  // dial above. Bluetooth auto-connect off throughout: the reconnect is
  // flipperlib's, whatever the setting says.
  group('a cable plugged in while flipperlib reconnects', () {
    /// A Bluetooth link that dropped and that flipperlib is bringing back: its
    /// session `connecting`, the client connecting, and no dial of the app's
    /// behind it.
    Future<void> reconnecting({bool usbAuto = true}) async {
      links = await serviceWith(usbAuto: usbAuto);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.connecting = true;
      client.reportSessions([connecting(ble('b1'))]);
      await settle();
      expect(client.disconnects, isEmpty, reason: 'premise: no cable yet');
    }

    /// flipperlib ending the session the abort called off: it drops and
    /// emits, which is what asks for the reconcile that dials the cable.
    Future<void> dropped() async {
      client.connecting = false;
      client.reportSessions(const []);
      await settle();
    }

    test('calls the reconnect off, and the cable is dialled', () async {
      await reconnecting();

      client.present = [usb('A')];
      client.plugged();
      await settle();
      expect(client.disconnects, ['ble:b1']);
      await dropped();

      expect(client.dialled, ['usb:A']);
      expect(links.autoConnectFailure, isNull);
      // Nothing of the app's was cancelled: the user's next try at the same
      // Flipper fails out loud.
      client.connectThrows = StateError('out of range');
      final entry = links.entries.firstWhere((e) => e.key == 'ble:b1');
      await expectLater(links.connect(entry), throwsStateError);
    });

    // The work runs on the session that is coming back. #750.
    for (final work in [FlipperWork.firmwareUpdate, FlipperWork.fileTransfer]) {
      test('leaves the reconnect to a ${work.name}, and takes the cable '
          'after it', () async {
        final done = Completer<void>();
        final running = client.activity.run(work, () => done.future);
        await reconnecting();

        client.present = [usb('A')];
        client.plugged();
        await settle();
        expect(client.disconnects, isEmpty);

        await dropped();
        expect(client.dialled, ['usb:A']);
        done.complete();
        await running;
      });
    }

    // An install over USB waits for the cable, not for this session: one the
    // app made over Bluetooth while the Flipper was away. #750.
    test('calls it off for a USB install that waits for its cable', () async {
      await reconnecting();
      final running = client.activity.run(
        FlipperWork.firmwareUpdate,
        () => links.awaitUsbReturn(usb('A')),
      );

      client.present = [usb('A')];
      client.plugged();
      await settle();
      expect(client.disconnects, ['ble:b1']);

      await dropped();
      client.reportSessions([connected(usb('A'))]);
      await running.timeout(const Duration(seconds: 5));
    });

    test('leaves a Bluetooth connect the user asked for', () async {
      links = await serviceWith(usbAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      final park = client.parkConnect = Completer<FlipperDevice>();
      final tap = links.connect(
        links.entries.firstWhere((e) => e.key == 'ble:b1'),
      );
      client.connecting = true;
      client.reportSessions([connecting(ble('b1'))]);
      await settle();

      client.present = [usb('A')];
      client.plugged();
      await settle();
      final disconnects = List.of(client.disconnects);
      client.parkConnect = null;
      client.connecting = false;
      park.complete(ble('b1'));
      await tap;

      expect(disconnects, isEmpty);
    });

    test('is left alone beside a link that is up', () async {
      // A second cable the USB tier would dial, so only the link that is up
      // can be what keeps the reconnect.
      await reconnecting();

      client.present = [usb('A'), usb('B')];
      client.reportSessions([connected(usb('A')), connecting(ble('b1'))]);
      client.plugged();
      await settle();

      expect(client.disconnects, isEmpty);
    });

    test('is left alone for a cable the USB tier would not dial', () async {
      await reconnecting(usbAuto: false);

      client.present = [usb('A')];
      client.plugged();
      await settle();

      expect(client.disconnects, isEmpty);
    });
  });

  group('a link the app is holding', () {
    // The rule this file exists for. `_holdUsbIds` is set by the session
    // report, not by the setting, and it outlives the link: a Flipper that
    // rebooted into the updater or had its cable knocked out is taken back.
    test('comes back even with the setting off', () async {
      links = await serviceWith(usbAuto: false);
      client.present = [usb('A')];
      client.reportSessions([connected(usb('A'))]);
      await settle();
      expect(client.dialled, isEmpty, reason: 'it is already up');

      client.reportSessions(const []);
      client.plugged();
      await settle();

      expect(client.dialled, ['usb:A']);
    });

    // #465. A desktop USB id *is* the port, so a Flipper that reboots into the
    // updater and re-enumerates on another `COM` number used to be a different
    // id to every hold - this tier had no candidate for it, nothing dialled it
    // with the setting off, and the install's own wait had no session to end
    // on.
    test('comes back on another port under the same serial', () async {
      links = await serviceWith(usbAuto: false);
      client.present = [usb('COM3', serial: 'flip-1')];
      client.reportSessions([connected(usb('COM3', serial: 'flip-1'))]);
      await settle();
      expect(client.dialled, isEmpty, reason: 'it is already up');

      client.reportSessions(const []);
      client.present = [usb('COM7', serial: 'flip-1')];
      client.plugged();
      await settle();

      expect(client.dialled, ['usb:COM7']);
    });

    // The serial decides, and a second Flipper is not a match.
    test('does not take back a different Flipper on a new port', () async {
      links = await serviceWith(usbAuto: false);
      client.present = [usb('COM3', serial: 'flip-1')];
      client.reportSessions([connected(usb('COM3', serial: 'flip-1'))]);
      await settle();

      client.reportSessions(const []);
      client.present = [usb('COM7', serial: 'flip-2')];
      client.plugged();
      await settle();

      expect(client.dialled, isEmpty);
    });

    // The deliberate limit of #465, pinned so that widening it stays a
    // decision: no usable serial means the port is the whole identity.
    test('is not taken back across ports without a serial', () async {
      links = await serviceWith(usbAuto: false);
      client.present = [usb('COM3')];
      client.reportSessions([connected(usb('COM3'))]);
      await settle();

      client.reportSessions(const []);
      client.present = [usb('COM7')];
      client.plugged();
      await settle();

      expect(client.dialled, isEmpty);
    });

    // `''` is Windows' "no serial", not a serial. Fusing every cable that
    // reports it into one identity would take an unrelated cable back under
    // another's hold - and `null` cannot catch that, because the guard being
    // checked is `isNotEmpty` and not the null check beside it.
    test('does not fuse two cables that report an empty serial', () async {
      links = await serviceWith(usbAuto: false);
      client.present = [usb('COM3', serial: '')];
      client.reportSessions([connected(usb('COM3', serial: ''))]);
      await settle();

      client.reportSessions(const []);
      client.present = [usb('COM7', serial: '')];
      client.plugged();
      await settle();

      expect(client.dialled, isEmpty);
    });

    // #460 across #465, and the whole state machine rather than the window
    // before the new port has a session. While the hold was one entry per
    // port, the take-back on the new port wrote no origin for it, so an
    // app-formed hold read as user-formed from then on and a setting the user
    // had since turned off took the link back anyway.
    test(
      'does not take an app-formed hold back after it changed port',
      () async {
        links = await serviceWith(usbAuto: true);
        client.present = [usb('COM3', serial: 'flip-1')];
        client.plugged();
        await settle();
        expect(client.dialled, ['usb:COM3'], reason: 'the app formed this one');
        client.reportSessions([connected(usb('COM3', serial: 'flip-1'))]);
        await settle();

        client.reportSessions(const []);
        client.present = [usb('COM7', serial: 'flip-1')];
        client.plugged();
        await settle();
        client.reportSessions([connected(usb('COM7', serial: 'flip-1'))]);
        await settle();

        await DeviceSettings.instance.setAutoConnectUsb(false);
        client.reportSessions(const []);
        client.present = const [];
        client.plugged();
        await settle();
        client.present = [usb('COM9', serial: 'flip-1')];
        client.plugged();
        await settle();

        expect(client.dialled, ['usb:COM3', 'usb:COM7']);
      },
    );

    // The other half of one-record-per-cable. Releasing a hold that is spread
    // over several ports has to release the Flipper, not the port the user
    // happened to press Disconnect on - otherwise a sibling entry answers for
    // the same cable and the app takes back a link the user explicitly let go,
    // with the setting off, for the life of the process.
    test('is let go across ports once the user lets it go', () async {
      links = await serviceWith(usbAuto: false);
      client.present = [usb('COM3', serial: 'flip-1')];
      client.reportSessions([connected(usb('COM3', serial: 'flip-1'))]);
      await settle();

      client.reportSessions(const []);
      client.present = [usb('COM7', serial: 'flip-1')];
      client.plugged();
      await settle();
      expect(client.dialled, ['usb:COM7'], reason: 'the hold came back');
      client.reportSessions([connected(usb('COM7', serial: 'flip-1'))]);
      await settle();

      await links.disconnectDevice(
        usb('COM7', serial: 'flip-1'),
        id: 'COM7',
        link: FlipperLink.usb,
      );
      client.reportSessions(const []);
      client.present = const [];
      client.plugged();
      await settle();
      client.present = [usb('COM9', serial: 'flip-1')];
      client.plugged();
      await settle();

      expect(client.dialled, ['usb:COM7']);
    });

    test('is let go for good once the user lets it go', () async {
      links = await serviceWith(usbAuto: false);
      client.present = [usb('A')];
      client.reportSessions([connected(usb('A'))]);
      await settle();

      await links.disconnectDevice(usb('A'), id: 'A', link: FlipperLink.usb);
      client.reportSessions(const []);
      client.plugged();
      await settle();

      expect(client.dialled, isEmpty);
    });

    // The user's own connect of the same link withdraws their Disconnect: a
    // cable they let go of and then took back is theirs again, so a drop
    // afterwards is taken back like any other. Never unplugged here, because
    // that ends the Disconnect by itself and would hide whether the connect
    // did.
    test('is taken back after the user connects it again', () async {
      links = await serviceWith(usbAuto: false);
      client.present = [usb('A')];
      client.reportSessions([connected(usb('A'))]);
      await settle();
      await links.disconnectDevice(usb('A'), id: 'A', link: FlipperLink.usb);
      client.reportSessions(const []);
      await settle();
      expect(client.dialled, isEmpty, reason: 'premise: let go');

      await links.connect(links.entries.firstWhere((e) => e.key == 'usb:A'));
      client.reportSessions([connected(usb('A'))]);
      await settle();
      client.reportSessions(const []);
      await settle();

      expect(client.dialled, ['usb:A', 'usb:A']);
    });

    // The suppression is about this device while it is here. Unplugging it
    // ends the statement, so plugging it in again is a fresh question.
    test('is dialled again after it has been away', () async {
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];
      await links.disconnectDevice(usb('A'), id: 'A', link: FlipperLink.usb);
      client.plugged();
      await settle();
      expect(client.dialled, isEmpty, reason: 'the user just let it go');

      client.present = const [];
      client.plugged();
      await settle();
      client.present = [usb('A')];
      client.plugged();
      await settle();

      expect(client.dialled, ['usb:A']);
    });

    test('stops anything else being dialled while it is up', () async {
      links = await serviceWith(usbAuto: true, bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.present = [usb('A'), usb('C')];
      client.reportSessions([connected(usb('A'))]);

      client.plugged();
      await settle();

      expect(client.dialled, isEmpty);
    });
  });

  /// The half of a hold nobody asked for. #460.
  ///
  /// The cases above about a hold have a user behind it - they report the
  /// session rather than letting the app dial - and the rule there is that a
  /// setting flipped afterwards does not take it back.
  /// Since #458 the app dials a cable at launch by itself, and that link
  /// entered the same set - so the hold tier went on taking it back after the
  /// user turned the setting off, on behalf of nobody. These cases are about
  /// which statements count as the user asking for the link after all, and
  /// the install path is one of them rather than a courtesy: `awaitUsbReturn`
  /// has no deadline, so a hold that stood down on its return would hang an
  /// install for good.
  group('a USB link the app formed by itself', () {
    /// The premise the whole group rests on: the app dials the cable, nobody
    /// having asked, and the session report makes it a hold like any other.
    Future<void> appDialled() async {
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];
      client.plugged();
      await settle();
      expect(client.dialled, [
        'usb:A',
      ], reason: 'premise: the app dialled this cable by itself');

      client.reportSessions([connected(usb('A'))]);
      await settle();
    }

    /// Out and back in, which is the user's own repro and the only thing that
    /// makes the cable a question again: the link is gone, so nothing is held,
    /// and the absence prunes `_UsbCable.autoTried`.
    Future<void> replug() async {
      client.reportSessions(const []);
      client.present = const [];
      client.plugged();
      await settle();
      client.present = [usb('A')];
      client.plugged();
      await settle();
    }

    // The tier is still one tier, and an app-formed hold is still in it: the
    // setting that formed the link is on, so taking it back is what it asked
    // for. Dropping app-formed entries from the hold tier outright would
    // leave this cable dialled by nothing at all - the tier below skips
    // everything `_holdUsbIds` holds.
    test('is taken back while the setting is still on', () async {
      await appDialled();

      await replug();

      expect(client.dialled, ['usb:A', 'usb:A']);
    });

    // The bug. Written against the old code first, where the second dial
    // happened with `trigger: 'holding this one'`.
    test('is not taken back once the user turns the setting off', () async {
      await appDialled();
      await DeviceSettings.instance.setAutoConnectUsb(false);

      await replug();

      expect(client.dialled, ['usb:A']);
    });

    // And what makes it an endorsement set rather than a flag. The user
    // pressing Connect is the statement the hold tier exists for, whoever
    // dialled the cable first.
    test('is taken back once the user has asked for it by hand', () async {
      await appDialled();
      await DeviceSettings.instance.setAutoConnectUsb(false);
      await replug();
      expect(client.dialled, ['usb:A'], reason: 'premise: it stood down');

      final entry = links.entries.firstWhere((e) => e.isUsb && e.id == 'A');
      await links.connect(entry);
      expect(client.dialled, [
        'usb:A',
        'usb:A',
      ], reason: 'premise: and the user dialled it themselves');
      client.reportSessions([connected(usb('A'))]);
      await settle();

      await replug();

      expect(client.dialled, ['usb:A', 'usb:A', 'usb:A']);
    });

    // The other by-hand path: the picker dialog, which dials the device it
    // was handed rather than a row of the connection list. Both are real -
    // `connectPickedDevice` for this one, `connectLinkEntry` for the case
    // above - and they reach `LinkService` through different methods, so one
    // case cannot stand in for the other.
    test('is taken back when the user picks it out of the dialog', () async {
      await appDialled();
      await DeviceSettings.instance.setAutoConnectUsb(false);
      await replug();
      expect(client.dialled, ['usb:A'], reason: 'premise: it stood down');

      await links.connectDevice(usb('A'));
      client.reportSessions([connected(usb('A'))]);
      await settle();

      await replug();

      expect(client.dialled, ['usb:A', 'usb:A', 'usb:A']);
    });

    // And it stays theirs. Taking a hold back records nothing deliberately:
    // if that counted as the app forming the link, an endorsed hold would
    // survive exactly one knocked-out cable with the setting off, and the
    // case above cannot tell - the dial it asserts happens before the
    // recording would.
    test('stays the user\'s once it has been taken back', () async {
      await appDialled();
      await DeviceSettings.instance.setAutoConnectUsb(false);
      await replug();

      final entry = links.entries.firstWhere((e) => e.isUsb && e.id == 'A');
      await links.connect(entry);
      client.reportSessions([connected(usb('A'))]);
      await settle();
      expect(client.dialled, [
        'usb:A',
        'usb:A',
      ], reason: 'premise: the user asked for this link');

      await replug();
      await replug();

      expect(client.dialled, ['usb:A', 'usb:A', 'usb:A', 'usb:A']);
    });

    // The origin does not outlive the hold: `disconnectDevice` lets go of
    // both. So a link that comes back without either writer having run - a
    // session flipperlib restored under the app, an activation from
    // elsewhere - is not still answered by the dial that formed the one
    // before it.
    test('loses its origin when the user lets the link go', () async {
      await appDialled();
      await links.disconnectDevice(usb('A'), id: 'A', link: FlipperLink.usb);
      await DeviceSettings.instance.setAutoConnectUsb(false);

      client.reportSessions([connected(usb('A'))]);
      await settle();

      await replug();

      expect(client.dialled, ['usb:A', 'usb:A']);
    });

    // Per cable, not a flag on the service. Measured: with the hold tier's
    // check written as `_appFormedUsbIds.isEmpty` rather than
    // `.contains(device.id)`, every other case in this group stays green -
    // none of them has an endorsed cable and an app-formed one in the air at
    // the same time, so none of them can tell a set from a flag.
    test('does not stand down a neighbour the user asked for', () async {
      await appDialled();

      // B arrives beside it and the user presses Connect on that one.
      client.present = [usb('A'), usb('B')];
      client.plugged();
      await settle();
      final entry = links.entries.firstWhere((e) => e.isUsb && e.id == 'B');
      await links.connect(entry);
      client.reportSessions([connected(usb('A')), connected(usb('B'))]);
      await settle();
      expect(client.dialled, [
        'usb:A',
        'usb:B',
      ], reason: 'premise: A was the app, B was the user');

      await DeviceSettings.instance.setAutoConnectUsb(false);
      client.reportSessions(const []);
      client.present = const [];
      client.plugged();
      await settle();
      client.present = [usb('A'), usb('B')];
      client.plugged();
      await settle();

      expect(client.dialled, [
        'usb:A',
        'usb:B',
        'usb:B',
      ], reason: 'B comes back because they asked for it; A stands down');
    });

    // The constraint #460 had to keep: the installer sends the Flipper into
    // the updater and waits for the port to come back, and that wait is only
    // over when the link is up again. With the setting off and nothing
    // endorsing the link, the app-formed hold would stand down on the return
    // and `awaitUsbReturn` - deliberately deadline-free - would never end.
    test(
      'is taken back across an install, whatever the setting says',
      () async {
        await appDialled();
        await DeviceSettings.instance.setAutoConnectUsb(false);

        final returned = links.awaitUsbReturn(usb('A'));
        await replug();

        expect(client.dialled, ['usb:A', 'usb:A']);

        // And the wait the install is sitting in ends, rather than this case
        // passing on a dial with nobody behind it.
        client.reportSessions([connected(usb('A'))]);
        await returned;
      },
    );
  });

  // The dial comes as soon as the Flipper is listed, and a failed one was the
  // only one until a replug, so the install said "Installing..." for good.
  group('a Flipper an install waits for, whose cable will not open', () {
    const pause = Duration(milliseconds: 50);
    final shipped = LinkService.usbReturnRetryDelay;
    setUp(() => LinkService.usbReturnRetryDelay = pause);
    tearDown(() => LinkService.usbReturnRetryDelay = shipped);

    final timedOut = PlatformException(
      code: 'UsbSerialPortAdapter',
      message: 'setPortParameters failed: controlTransfer failed',
    );

    /// The Flipper left to install and is listed again; its dial fails with
    /// [error].
    Future<void> comesBack(Object error) async {
      client.connectThrows = error;
      client.present = [usb('A')];
      client.plugged();
      await settle();
      expect(client.dialled, ['usb:A'], reason: 'premise: dialled once');
    }

    test('is dialled again, and the install ends once it opens', () async {
      links = await serviceWith(usbAuto: true);
      final returned = links.awaitUsbReturn(usb('A'));
      await comesBack(timedOut);

      client.connectThrows = null;
      await settle();
      expect(client.dialled, ['usb:A', 'usb:A']);

      client.reportSessions([connected(usb('A'))]);
      await returned.timeout(const Duration(seconds: 5));
    });

    test('is dialled a limited number of times', () async {
      links = await serviceWith(usbAuto: true);
      unawaited(links.awaitUsbReturn(usb('A')));
      await comesBack(timedOut);

      for (var i = 0; i < LinkService.usbReturnRetries + 2; i++) {
        await settle(forReconcile: false);
      }

      expect(client.dialled, hasLength(1 + LinkService.usbReturnRetries));
    });

    for (final (what, error) in <(String, Object)>[
      ('the user refused the permission', FlipperUsbPermissionDeniedError()),
      (
        'nobody answered the permission dialog',
        FlipperUsbOpenUnansweredError('A', const Duration(seconds: 90)),
      ),
    ]) {
      test('is not dialled again when $what', () async {
        links = await serviceWith(usbAuto: true);
        unawaited(links.awaitUsbReturn(usb('A')));
        await comesBack(error);

        await settle(forReconcile: false);

        expect(client.dialled, ['usb:A']);
      });
    }

    test('is not dialled again once the user disconnected it', () async {
      links = await serviceWith(usbAuto: true);
      unawaited(links.awaitUsbReturn(usb('A')));
      await comesBack(timedOut);

      await links.disconnectDevice(usb('A'), id: 'A', link: FlipperLink.usb);
      await settle();

      expect(client.dialled, ['usb:A']);
    });

    test('waits longer before each further dial', () async {
      LinkService.usbReturnRetryDelay = const Duration(milliseconds: 400);
      links = await serviceWith(usbAuto: true);
      unawaited(links.awaitUsbReturn(usb('A')));
      final clock = Stopwatch()..start();
      final at = <Duration>[];
      client.onDial = () => at.add(clock.elapsed);
      await comesBack(timedOut);

      while (at.length < 3) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(at[1] - at[0], greaterThan(LinkService.usbReturnRetryDelay));
      expect(at[2] - at[1], greaterThan(LinkService.usbReturnRetryDelay * 2));
    });

    // Replugged before the retry was due: that dial's answer is the newer one.
    test('leaves a permission refused meanwhile refused', () async {
      LinkService.usbReturnRetryDelay = const Duration(milliseconds: 1500);
      links = await serviceWith(usbAuto: true);
      unawaited(links.awaitUsbReturn(usb('A')));
      await comesBack(timedOut);

      client.connectThrows = FlipperUsbPermissionDeniedError();
      client.present = [];
      client.plugged();
      await settle();
      client.present = [usb('A')];
      client.plugged();
      await settle();
      expect(client.dialled, ['usb:A', 'usb:A'], reason: 'premise: replugged');

      await Future<void>.delayed(LinkService.usbReturnRetryDelay);
      await settle(forReconcile: false);

      expect(client.dialled, ['usb:A', 'usb:A']);
    });

    // Which is what the hint on the device page invites.
    test('is still dialled again after a connect by hand failed too', () async {
      LinkService.usbReturnRetryDelay = const Duration(seconds: 1);
      links = await serviceWith(usbAuto: true);
      unawaited(links.awaitUsbReturn(usb('A')));
      await comesBack(timedOut);

      await expectLater(links.connectDevice(usb('A')), throwsA(timedOut));
      await settle(forReconcile: false);
      expect(client.dialled, ['usb:A', 'usb:A'], reason: 'premise: by hand');

      client.connectThrows = null;
      // The second pause, twice the first.
      await Future<void>.delayed(LinkService.usbReturnRetryDelay * 2);
      await settle(forReconcile: false);

      expect(client.dialled, ['usb:A', 'usb:A', 'usb:A']);
    });

    test('does not call off the remembered dial over Bluetooth', () async {
      LinkService.usbReturnRetryDelay = const Duration(seconds: 1);
      client.waitsInRange = 0;
      links = await serviceWith(usbAuto: true, bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      unawaited(links.awaitUsbReturn(usb('A')));
      await comesBack(timedOut);
      await settle(forReconcile: false);

      final park = client.parkConnect = Completer<FlipperDevice>();
      client.waits.last.answer(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      client.reportSessions([connecting(ble('b1'))]);
      await Future<void>.delayed(LinkService.usbReturnRetryDelay);
      await settle(forReconcile: false);

      expect(client.disconnects, isEmpty);
      expect(client.dialled, ['usb:A', 'ble:b1']);

      // Put off rather than dropped.
      client.parkConnect = null;
      client.connectThrows = null;
      client.reportSessions([]);
      park.completeError(StateError('out of range'));
      await Future<void>.delayed(LinkService.usbReturnRetryDelay);
      await settle(forReconcile: false);
      expect(client.dialled, ['usb:A', 'ble:b1', 'usb:A']);
    });

    test('is not dialled again once the install stopped waiting', () async {
      LinkService.usbReturnRetryDelay = const Duration(seconds: 1);
      links = await serviceWith(usbAuto: true);
      final returned = links.awaitUsbReturn(usb('A', name: 'Flipper Zoe'));
      await comesBack(timedOut);

      client.reportSessions([connected(ble('b1', name: 'Flipper Zoe'))]);
      await returned.timeout(const Duration(seconds: 5));
      client.reportSessions([]);
      await Future<void>.delayed(LinkService.usbReturnRetryDelay);
      await settle(forReconcile: false);

      expect(client.dialled, ['usb:A']);
    });

    test('is dialled once when no install waits for it', () async {
      links = await serviceWith(usbAuto: true);
      await comesBack(timedOut);

      await settle(forReconcile: false);

      expect(client.dialled, ['usb:A']);
    });

    test('is dialled once when the install waits for another one', () async {
      links = await serviceWith(usbAuto: true);
      unawaited(links.awaitUsbReturn(usb('B')));
      await comesBack(timedOut);

      await settle(forReconcile: false);

      expect(client.dialled, ['usb:A']);
    });
  });

  group('the remembered Flipper', () {
    test('is dialled by the canonical id, under the remembered name', () async {
      // The whole chain #444 is about, in one case: an upper-case id as a
      // build on universal_ble 2.x wrote it, sitting on disk, through `_load`
      // and `lastDevice` and `_autoDial` to the address handed to
      // `connectBleAddress`.
      //
      // It used to start at `remember` - the id came from `fromDevice`, not
      // off disk - because `serviceWith` cleared the store, and the load side
      // was covered separately. The two met in the middle and nothing drove
      // the join. #452 made the store's memo resettable, which is what seeding
      // disk here needs.
      links = await serviceWith(
        bleAuto: true,
        stored: [
          storedEntry(storedById, 'Flipper Zoe', '2026-10-01T10:00:00.000'),
        ],
      );

      client.plugged();
      await settle();

      expect(client.dialled, ['ble:$reportedById']);
      // A name that is not the id, which is two claims in one assertion: the
      // row's name comes from the stored `name` field, and the fold was
      // applied to the id and not to it - `canonicalBleDeviceId` lower-cases,
      // so a fold on this field would read `flipper zoe`. Every other case in
      // this file sets `name == id` through `ble()` and so can tell neither.
      expect(links.entries.single.name, 'Flipper Zoe');
    });

    test('is dialled when nothing is plugged in', () async {
      links = await serviceWith(bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));

      client.plugged();
      await settle();

      expect(client.dialled, ['ble:b1']);
    });

    test('is not dialled while the setting is off', () async {
      links = await serviceWith(bleAuto: false);
      await KnownDevicesStore.instance.remember(ble('b1'));

      client.plugged();
      await settle();

      expect(client.dialled, isEmpty);
    });

    // The ordering is not new - the USB branch has always returned before
    // the remembered device. What changed is the default: with
    // `autoConnectUsb` off the candidate list was empty, so control fell
    // through to the radio with the Flipper sitting on a cable.
    test('is not dialled past a Flipper on the cable', () async {
      links = await serviceWith(usbAuto: true, bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.present = [usb('A')];

      client.plugged();
      await settle();

      expect(client.dialled, ['usb:A']);
    });

    // The other side of that ordering, and what keeps a cable the app cannot
    // open - a declined USB prompt, a port another process holds - from
    // costing the user every link: the id stays in `_UsbCable.autoTried`, so
    // the reconcile the refusal itself schedules skips the cable and the radio
    // gets its turn. Driven by the session emission rather than a replug,
    // because that is the trigger production has; the hint is asserted so the
    // refusal is load-bearing rather than decoration - without it a dial that
    // *worked* would leave `dialled` looking exactly the same, this fake
    // reporting no session either way.
    test('gets its turn once the cable has refused', () async {
      links = await serviceWith(usbAuto: true, bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.present = [usb('A')];
      client.connectThrows = StateError('USB permission denied');

      client.plugged();
      await settle();

      expect(
        client.dialled,
        ['usb:A'],
        reason:
            'settle is under two debounces, so the rescheduled pass has not '
            'landed yet',
      );
      expect(
        links.autoConnectFailure?.name,
        'A',
        reason: 'and it refused - a dial that worked looks the same in dialled',
      );

      // No second plug: the refusal's own emission scheduled this pass.
      await settle();

      expect(client.dialled, ['usb:A', 'ble:b1']);
    });

    // Once per run, not once per reconcile. A radio that is off, or a Flipper
    // that is out of range, answers every attempt the same way, and the app
    // must not spend the session asking.
    test('is dialled once, however many times the cable moves', () async {
      links = await serviceWith(bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.connectThrows = StateError('out of range');

      client.plugged();
      await settle();
      client.plugged();
      await settle();
      client.plugged();
      await settle();

      expect(client.dialled, ['ble:b1']);
    });

    test('is not dialled after the user let it go', () async {
      links = await serviceWith(bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));

      await links.disconnectDevice(ble('b1'), id: 'b1', link: FlipperLink.ble);
      client.plugged();
      await settle();

      expect(client.dialled, isEmpty);
    });
  });

  // #529: one 30 s attempt at launch, and a Flipper switched on a minute later
  // was never connected for the rest of the run. The service now asks
  // flipperlib to wait for it and dials when the wait answers.
  group('the remembered Flipper out of range', () {
    /// Launched with the remembered Flipper out of range: the wait is asked
    /// for and nothing answers it.
    Future<FakeWait> waiting({bool usbAuto = false}) async {
      links = await serviceWith(usbAuto: usbAuto, bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.waitsInRange = 0;
      client.plugged();
      await settle();
      return client.waits.single;
    }

    LinkEntry row() => links.entries.singleWhere((e) => e.key == 'ble:b1');

    test('is waited for, not dialled', () async {
      final wait = await waiting();

      expect(client.dialled, isEmpty);
      expect(wait.id, 'b1');
      expect(row().waiting, isTrue);
      expect(
        row().busy,
        isFalse,
        reason: 'nothing holds the radio, so a tap must still dial it',
      );
    });

    // The row's waiting is read off the wait as the entries are built, so the
    // card redraws only if something says so: what it shows is what the last
    // notification said, which is what this reads.
    test('tells listeners when it starts and stops waiting', () async {
      links = await serviceWith(bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.waitsInRange = 0;
      bool? heard;
      links.addListener(
        () => heard = links.entries
            .where((e) => e.key == 'ble:b1')
            .firstOrNull
            ?.waiting,
      );
      client.plugged();
      await settle();
      final armed = heard;

      client.waits.single.answer(false);
      await settle(forReconcile: false);

      expect(armed, isTrue);
      expect(heard, isFalse);
    });

    // Its own row, and not every Bluetooth row: another remembered Flipper
    // is not the one waited for.
    test('says waiting on its own row only', () async {
      links = await serviceWith(bleAuto: true);
      client.present = [usb('A')];
      await KnownDevicesStore.instance.remember(ble('b2'));
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.waitsInRange = 0;
      client.plugged();
      await settle();
      expect(client.waits.single.id, 'b1', reason: 'premise: the last one');
      expect(links.entries.map((e) => e.key), contains('ble:b2'));

      expect(
        [
          for (final e in links.entries)
            if (e.waiting) e.key,
        ],
        ['ble:b1'],
      );
    });

    test('is dialled when it comes in range', () async {
      final wait = await waiting();

      wait.answer(true);
      // Half the debounce: the answer runs the reconcile itself, without it.
      await Future<void>.delayed(LinkService.usbDebounce ~/ 2);

      expect(client.dialled, ['ble:b1']);
      expect(row().waiting, isFalse);
    });

    test('is waited for again after the dial failed', () async {
      final wait = await waiting();
      client.connectThrows = StateError('GATT 133');

      wait.answer(true);
      await settle();
      await settle(forReconcile: false);

      expect(client.dialled, ['ble:b1']);
      expect(client.waits, hasLength(2));
      expect(client.waits.last.open, isTrue);
      expect(row().waiting, isTrue);
      expect(
        links.autoConnectFailure?.name,
        'b1',
        reason: 'the refusal is still said, under the waiting row',
      );
    });

    // A Flipper in range that refuses is a bond or a firmware, not distance,
    // and each dial can raise the pairing prompt again.
    test('is given up on after three refusals in a row', () async {
      links = await serviceWith(bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.waitsInRange = 10;
      client.connectThrows = StateError('GATT 133');

      client.plugged();
      for (var i = 0; i < 6; i++) {
        await settle(forReconcile: false);
      }

      expect(client.dialled, ['ble:b1', 'ble:b1', 'ble:b1']);
      expect(client.waits, hasLength(3));
      expect(row().waiting, isFalse);
      expect(links.autoConnectFailure?.name, 'b1');
    });

    test('counts refusals in a row, not in all', () async {
      links = await serviceWith(bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.waitsInRange = 0;
      client.connectThrows = StateError('GATT 133');
      client.plugged();
      await settle();

      // Refused, connected, refused, refused: two in a row, not four.
      for (final refuses in [true, false, true, true]) {
        client.connectThrows = refuses ? StateError('GATT 133') : null;
        client.waits.last.answer(true);
        await settle();
        // The link that came up drops again; the sessions emitted are what
        // asks for the next wait, as they do on a phone.
        if (!refuses) client.reportSessions(const []);
        await settle(forReconcile: false);
      }

      expect(client.dialled, hasLength(4));
      expect(client.waits, hasLength(5));
      expect(client.waits.last.open, isTrue);
    });

    test('a tap on it dials it, and the wait is stopped first', () async {
      // flipperlib calls the wait off for the connect too, but its answer
      // arriving mid-dial would put a connecting row back to idle.
      final wait = await waiting();

      await links.connect(row());

      expect(wait.isCancelled, isTrue);
      expect(client.dialled, ['ble:b1']);
    });

    // The client says nothing is connecting until flipperlib makes the
    // session, which is after the connect has waited for the radio and its
    // queue. A reconcile in that window - here a cable event - must not arm
    // the wait the tap just stopped: on Android it would be a pending connect
    // beside the dial.
    // flipperlib reports the session connecting before the reconcile that
    // stands the wait down runs: the row is connecting in that moment, not
    // both.
    test('is not shown waiting while its session connects', () async {
      await waiting();

      client.reportSessions([connecting(ble('b1'))]);

      expect(row().busy, isTrue);
      expect(row().waiting, isFalse);
    });

    test('is not waited for while a tap dials it', () async {
      await waiting();
      final park = client.parkConnect = Completer<FlipperDevice>();

      final tap = links.connect(row());
      await Future<void>.delayed(Duration.zero);
      client.plugged();
      await settle();
      final waits = client.waits.length;
      final busy = row().busy;
      park.complete(ble('b1'));
      await tap;

      expect(waits, 1, reason: 'not armed again mid-dial');
      expect(busy, isTrue);
    });

    test(
      'a wait still letting go does not take the next one with it',
      () async {
        final first = await waiting();
        first.letsGoSlowly = true;

        links.suspended = true;
        links.suspended = false;
        await settle();
        expect(client.waits, hasLength(2), reason: 'premise: waiting again');

        first.answer(false);
        await settle(forReconcile: false);
        expect(row().waiting, isTrue);

        client.waits.last.answer(true);
        await settle();
        expect(client.dialled, ['ble:b1']);
      },
    );

    test('is waited for again once the user dials it by hand', () async {
      links = await serviceWith(bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.waitsInRange = 3;
      client.connectThrows = StateError('GATT 133');
      client.plugged();
      for (var i = 0; i < 6; i++) {
        await settle(forReconcile: false);
      }
      expect(client.waits, hasLength(3), reason: 'premise: it gave up');

      await expectLater(links.connect(row()), throwsStateError);
      client.plugged();
      await settle();

      expect(client.waits, hasLength(4));
    });

    test(
      'says when it is waiting for Bluetooth rather than the Flipper',
      () async {
        final wait = await waiting();

        wait.radioOn.value = false;
        expect(row().activity, LinkActivity.waitingForBluetooth);
        expect(row().waiting, isTrue, reason: 'still waiting, and still stops');

        wait.radioOn.value = true;
        expect(row().activity, LinkActivity.waiting);
      },
    );

    // The tap the radio-off row invites. A connect refused before it made a
    // session emits nothing, so without a reconcile of its own the wait it
    // stopped would not start again until something unrelated happened.
    test('is waited for again after a tap that came to nothing', () async {
      final wait = await waiting();
      client.connectThrows = StateError('Bluetooth is off');

      await expectLater(links.connect(row()), throwsStateError);
      await settle();

      expect(wait.isCancelled, isTrue);
      expect(client.waits, hasLength(2));
      expect(row().waiting, isTrue);
    });

    // Found, but the reconcile stood back for a connect in flight; then
    // auto-connect was suspended. What was found before is not a reason to
    // dial after: the Flipper may be long gone.
    test('is not dialled on an old answer after a suspend', () async {
      final wait = await waiting();
      client.connecting = true;
      wait.answer(true);
      await settle();
      expect(client.dialled, isEmpty, reason: 'premise: it stood back');

      links.suspended = true;
      client.connecting = false;
      links.suspended = false;
      await settle();

      expect(client.dialled, isEmpty);
      expect(client.waits, hasLength(2));
    });

    test('a wait that ends unanswered puts the row back', () async {
      // flipperlib's own reasons: a connect to the same Flipper, no adapter,
      // a link it stopped reconnecting, a wait that failed. None asks for
      // another wait at once.
      final wait = await waiting();

      wait.answer(false);
      await settle(forReconcile: false);

      expect(client.dialled, isEmpty);
      expect(client.waits, hasLength(1));
      expect(row().waiting, isFalse);
    });

    group('stops', () {
      test('when the user stops it, and stays stopped', () async {
        final wait = await waiting();

        await links.disconnect(row());
        client.plugged();
        await settle();

        expect(wait.isCancelled, isTrue);
        expect(client.waits, hasLength(1));
        expect(row().waiting, isFalse);
        expect(client.dialled, isEmpty);
      });

      // The Flipper the user just took off the cable is often this one, and
      // the wait would take it straight back over the radio.
      test('when the user lets go of a cable', () async {
        final wait = await waiting();

        await links.disconnectDevice(usb('A'), id: 'A', link: FlipperLink.usb);
        client.plugged();
        await settle();

        expect(wait.isCancelled, isTrue);
        expect(client.waits, hasLength(1));
      });

      test('until the user connects by hand', () async {
        await waiting();
        await links.disconnect(row());

        await links.connect(row());
        client.plugged();
        await settle();

        expect(client.waits, hasLength(2));
      });

      test('until the user connects through the search, too', () async {
        await waiting();
        await links.disconnect(row());

        await links.connectDevice(usb('A'));
        await settle();

        expect(client.waits, hasLength(2));
      });

      test('when a cable is dialled', () async {
        final wait = await waiting(usbAuto: true);

        client.present = [usb('A')];
        client.plugged();
        await settle();

        expect(wait.isCancelled, isTrue);
        expect(client.dialled.first, 'usb:A');
      });

      test('while a Flipper is connected', () async {
        final wait = await waiting();

        client.reportSessions([connected(usb('A'))]);
        await settle();

        expect(wait.isCancelled, isTrue);
        expect(client.waits, hasLength(1));
      });

      test('when the setting is turned off', () async {
        final wait = await waiting();

        await DeviceSettings.instance.setAutoConnectBle(false);
        await settle();

        expect(wait.isCancelled, isTrue);
        expect(row().waiting, isFalse);
      });

      test('while auto-connect is suspended, and starts again after', () async {
        final wait = await waiting();

        links.suspended = true;
        expect(wait.isCancelled, isTrue);
        expect(row().waiting, isFalse);

        links.suspended = false;
        await settle();
        expect(client.waits, hasLength(2));
      });

      test('when the service is disposed', () async {
        // Built by hand: `serviceWith` disposes in its tear-down, and a second
        // dispose asserts.
        SharedPreferences.setMockInitialValues(const {});
        await rewindDeviceSettings(usbAuto: true, bleAuto: true);
        await KnownDevicesStore.instance.remember(ble('b1'));
        client.waitsInRange = 0;
        final service = linkServiceFor(client);
        client.plugged();
        await settle();

        service.dispose();

        expect(client.waits.single.isCancelled, isTrue);
      });

      test('when its Flipper is forgotten', () async {
        final wait = await waiting();

        await links.forget(row());
        await settle();

        expect(wait.isCancelled, isTrue);
        expect(client.waits, hasLength(1));
      });

      // Still the last-connected Flipper, of the ones the app remembers.
      test('and waits for the next one, when one is remembered', () async {
        links = await serviceWith(bleAuto: true);
        await KnownDevicesStore.instance.remember(ble('b2'));
        await KnownDevicesStore.instance.remember(ble('b1'));
        client.waitsInRange = 0;
        client.plugged();
        await settle();
        final first = client.waits.single;
        expect(first.id, 'b1', reason: 'premise: the last one is waited for');

        await links.forget(row());
        await settle();

        expect(first.isCancelled, isTrue);
        expect(client.waits.map((w) => w.id), ['b1', 'b2']);
        expect(
          links.entries.singleWhere((e) => e.key == 'ble:b2').waiting,
          isTrue,
        );
      });
    });
  });

  /// What the device page has to show for an attempt nobody watched.
  ///
  /// Everything above is about *whether* the app dials. This is about what is
  /// left when it did and the Flipper said no: the attempt has no gesture
  /// behind it, so there is nothing to put a dialog on, and the condition
  /// outlives it - the id stays in `_UsbCable.autoTried`, and nothing dials it
  /// again until something changes. Until #120 the only record
  /// was a log line, and the cable simply did nothing.
  // The safety property the default rests on, and the Bluetooth half of the
  // case above: `held` is computed from every session rather than the USB
  // ones, so a cable appearing cannot pull the user off a Bluetooth link that
  // is already up. Scoping `held` to USB would otherwise keep the suite green.
  // `bleAuto` is left off deliberately - nothing is remembered here, so the
  // radio is not a candidate either way and `held` is the only thing that can
  // make the cable stand down.
  group('a Bluetooth link the app is holding', () {
    test('stops a cable being dialled', () async {
      links = await serviceWith(usbAuto: true);
      client.reportSessions([connected(ble('b1'))]);
      client.present = [usb('A')];

      client.plugged();
      await settle();

      expect(client.dialled, isEmpty);
    });
  });

  // The remembered Flipper is the Bluetooth auto-connect's only target, and
  // `_onSessions` is the only thing that writes it. Every case above seeds the
  // store by hand, so none of them could see the write not happening.
  group('a Bluetooth Flipper that comes up', () {
    List<String> remembered() => [
      for (final known in KnownDevicesStore.instance.devices) known.id,
    ];

    test('is remembered after it reported connecting first', () async {
      links = await serviceWith();
      await settle();

      // The sequence every real connect produces. Remembering only an id the
      // previous emission did not hold read `connecting` as already known,
      // so the `connected` that followed was never new and nothing was
      // written: the store kept whatever it had, and the Bluetooth
      // auto-connect had no target.
      client.reportSessions([connecting(ble('b1'))]);
      await settle();
      client.reportSessions([connected(ble('b1'))]);
      await settle();

      expect(remembered(), ['b1']);
    });

    // Remembering writes the whole preferences file and puts the Flipper
    // first for the next launch. An in-place reconnect is `connected`,
    // `connecting`, `connected` again, and it is not a link coming up; nor is
    // any other event while it stays up.
    test('is remembered once, not again when it reconnects', () async {
      links = await serviceWith();
      await settle();
      var writes = 0;
      void count() => writes++;
      KnownDevicesStore.instance.addListener(count);
      addTearDown(() => KnownDevicesStore.instance.removeListener(count));

      client.reportSessions([connecting(ble('b1'))]);
      await settle();
      client.reportSessions([connected(ble('b1'))]);
      await settle();
      final afterUp = writes;
      expect(afterUp, greaterThan(0), reason: 'premise: it was remembered');

      client.reportSessions([connecting(ble('b1'))]);
      await settle();
      client.reportSessions([connected(ble('b1'))]);
      await settle();
      client.reportSessions([connected(ble('b1')), connected(usb('A'))]);
      await settle();

      expect(writes, afterUp);
    });

    test('is not remembered while it is only connecting', () async {
      links = await serviceWith();
      await settle();

      client.reportSessions([connecting(ble('b1'))]);
      await settle();

      expect(remembered(), isEmpty);
    });

    test('becomes the Flipper the next launch dials', () async {
      links = await serviceWith();
      await settle();
      client.reportSessions([connecting(ble('b1'))]);
      await settle();
      client.reportSessions([connected(ble('b1'))]);
      await settle();

      // A second launch over the same disk: the store re-reads it, and a
      // fresh service has not tried the radio yet. The first one is left to
      // its teardown; its client still holds the link, so it dials nothing.
      KnownDevicesStore.instance.debugReset();
      final next = FakeDialClient();
      addTearDown(next.close);
      final relaunched = linkServiceFor(next);
      addTearDown(relaunched.dispose);
      await DeviceSettings.instance.setAutoConnectBle(true);
      next.plugged();
      await settle();

      expect(next.dialled, ['ble:b1']);
    });
  });

  group('an auto-connect that failed', () {
    Future<LinkService> failedUsbAttempt() async {
      final service = await serviceWith(usbAuto: true);
      client.present = [usb('A')];
      client.connectThrows = StateError('port busy');
      client.plugged();
      await settle();
      return service;
    }

    test('is kept, not only logged', () async {
      links = await failedUsbAttempt();

      expect(links.autoConnectFailure, isNotNull);
    });

    test('names the Flipper it was dialling', () async {
      links = await failedUsbAttempt();

      expect(links.autoConnectFailure?.name, 'A');
    });

    // The hint shows the same sentence the picker's dialog would, and that
    // sentence is chosen from this.
    test('keeps what was thrown', () async {
      links = await failedUsbAttempt();

      expect('${links.autoConnectFailure?.error}', contains('port busy'));
    });

    test('is not there when the attempt worked', () async {
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];

      client.plugged();
      await settle();

      expect(links.autoConnectFailure, isNull);
    });

    test('is not there before anything was attempted', () async {
      links = await serviceWith(usbAuto: true);

      expect(links.autoConnectFailure, isNull);
    });

    // Unplugging is also what lets the next appearance be dialled again, so
    // the hint would be describing a situation that no longer holds.
    test('goes when the Flipper is unplugged', () async {
      links = await failedUsbAttempt();

      client.present = const [];
      client.plugged();
      await settle();

      expect(links.autoConnectFailure, isNull);
    });

    test('goes when that Flipper comes up anyway', () async {
      links = await failedUsbAttempt();

      client.reportSessions([connected(usb('A'))]);
      await settle();

      expect(links.autoConnectFailure, isNull);
    });

    // A different Flipper connecting does not answer it. The sharp case in
    // #120 is exactly this: two links held, a third refused, and the page
    // looking entirely connected.
    test('stays while a different Flipper is the connected one', () async {
      links = await failedUsbAttempt();

      client.reportSessions([connected(usb('B'))]);
      await settle();

      expect(links.autoConnectFailure, isNotNull);
    });

    // The picker reports its own outcome, so there is nothing left for the
    // hint to say - whatever the hand-dialled attempt then does.
    test('goes when the user dials it themselves', () async {
      links = await failedUsbAttempt();

      await expectLater(links.connectDevice(usb('A')), throwsA(anything));

      expect(links.autoConnectFailure, isNull);
    });

    test('goes when the user puts it away', () async {
      links = await failedUsbAttempt();

      links.dismissAutoConnectFailure();

      expect(links.autoConnectFailure, isNull);
    });

    test('notifies when it arrives', () async {
      links = await serviceWith(usbAuto: true);
      client.present = [usb('A')];
      client.connectThrows = StateError('port busy');
      var notified = 0;
      links.addListener(() => notified++);

      client.plugged();
      await settle();

      expect(notified, greaterThan(0));
    });

    test('is recorded for BLE too, and says so', () async {
      links = await serviceWith(bleAuto: true);
      await KnownDevicesStore.instance.remember(ble('b1'));
      client.connectThrows = StateError('out of range');

      client.plugged();
      await settle();

      expect(links.autoConnectFailure?.isBle, isTrue);
      expect(links.autoConnectFailure?.name, 'b1');
    });
  });
}
