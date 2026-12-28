// What the `LinkService` tests share: the feed half of a fake client, the
// rewind of the settings the service reads, the builder that registers a
// service for the wait (`linkServiceFor`), the wait for a reconcile, which
// checks that one ran, and - re-exported from `fake_device.dart` - the devices
// they hand the service.
//
// Shared rather than copied, because a copy goes wrong where no one file
// shows it: a submodule signature is tracked once per copy, a fake keeps its
// name after an edit leaves it unlike the others, an order of steps that
// matters is written out by hand each time, and a wait has no path back to
// the constant it was derived from. #468.
//
// A file keeps what it is about: its own dial - `connect`, `openCli`, what
// parks and what throws - and its own way of building the service, which
// closes over its own client - and, if it calls `settle()`, goes through
// `linkServiceFor`, so that the wait has a service to check.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:flutter_test/flutter_test.dart';
import 'package:qunleashed/services/connection/device_settings.dart';
import 'package:qunleashed/services/connection/link_service.dart';

export 'fake_device.dart' show ble, usb;

/// A session on [device], in front and up unless the case says otherwise.
FlipperSessionInfo held(
  FlipperDevice device, {
  bool connected = true,
  bool connecting = false,
  bool active = true,
}) => FlipperSessionInfo(
  device: device,
  connected: connected,
  connecting: connecting,
  active: active,
);

/// The half of a fake [FlipperClient] that no [LinkService] test is about: the
/// four streams the service subscribes to in `start`, what the platform
/// reports as present, the sessions held, the answers read off those, and a
/// switch to RPC and disconnects that do nothing.
///
/// A class that mixes this in brings its own dial, if it has one -
/// `connect`, [dialBleAddress], `openCli` - and can still declare any member
/// here; its own wins. That is how `link_recovery_test.dart` counts the
/// subscriptions on [sessionsStream] and `link_entries_test.dart` turns some
/// ports away in [isFlipperDevice]. Whatever neither declares falls to
/// [noSuchMethod], so a member the service starts reading throws rather than
/// answering something made up.
mixin LinkFeedFake implements FlipperClient {
  final _usbEvents = StreamController<void>.broadcast();
  final _sessions = StreamController<List<FlipperSessionInfo>>.broadcast();
  final _connection = StreamController<FlipperConnectionState>.broadcast();
  final _heard = StreamController<FlipperDevice>.broadcast();

  /// Everything the platform reports, USB and BLE alike: [devices] and
  /// [refreshUsbOnly] both answer it, and `_refreshUsb` filters it down.
  List<FlipperDevice> present = const [];

  @override
  List<FlipperSessionInfo> sessions = const [];

  Future<void> close() async {
    await _usbEvents.close();
    await _sessions.close();
    await _connection.close();
    await _heard.close();
  }

  /// A cable event, which is what drives a re-enumeration.
  void plugged() => _usbEvents.add(null);

  /// Reports the sessions the client now holds, which is also what tells the
  /// service a USB link is one the app is holding.
  void reportSessions(List<FlipperSessionInfo> now) {
    sessions = now;
    _sessions.add(now);
  }

  /// A link changing state, as [connectionStream] carries it.
  void reportLink(FlipperConnectionState state) => _connection.add(state);

  /// The radio hearing [device], as [bleHeard] carries it.
  void reportHeard(FlipperDevice device) => _heard.add(device);

  @override
  Stream<void> get usbEvents => _usbEvents.stream;

  @override
  Stream<List<FlipperSessionInfo>> get sessionsStream => _sessions.stream;

  @override
  Stream<FlipperConnectionState> get connectionStream => _connection.stream;

  @override
  Stream<FlipperDevice> get bleHeard => _heard.stream;

  @override
  List<FlipperDevice> get devices => present;

  @override
  Future<List<FlipperDevice>> refreshUsbOnly() async => present;

  @override
  bool get isConnecting => false;

  @override
  bool get isConnected => sessions.any((s) => s.connected);

  @override
  FlipperDevice? get connectedDevice =>
      sessions.where((s) => s.connected).map((s) => s.device).firstOrNull;

  @override
  FlipperDevice? get connectingDevice => null;

  @override
  bool isDeviceConnected(String id, {FlipperLink? link}) => sessions.any(
    (s) =>
        s.connected &&
        s.device.id == id &&
        (link == null || s.device.link == link),
  );

  @override
  bool isFlipperDevice(FlipperDevice device) => true;

  @override
  String? getNameOf(FlipperDevice device) => null;

  /// flipperlib's signature, written once: what the dial does is
  /// [dialBleAddress]. No fake here reads [name] or [timeout].
  @override
  Future<FlipperDevice> connectBleAddress(
    String address, {
    String? name,
    Duration timeout = FlipperClient.bleAddressConnectTimeout,
  }) => dialBleAddress(address);

  /// What a Bluetooth dial to [address] does in this fake. Undeclared, it
  /// falls to [noSuchMethod]: `link_entries_test.dart`'s fake dials nothing.
  Future<FlipperDevice> dialBleAddress(String address);

  @override
  Future<void> switchToRpcMode() async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> disconnectDevice(String id, {FlipperLink? link}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Puts [DeviceSettings] back to a fresh read of this case's preferences, and
/// then auto-connect over USB to [usbAuto] and over Bluetooth to [bleAuto].
///
/// `DeviceSettings` is a singleton that caches its load, so seeding the
/// preference values alone does nothing after the first case has read them.
/// Each step is where it is for a reason:
///
///  * [DeviceSettings.reset] first, so that the read below is a real one, of
///    the preferences this case seeded, and not an earlier case's memo.
///  * `load` next, before the setters. A setter returns early when the field
///    already holds its value, and a read overwrites every field when it
///    lands - so a setter run before the read can skip a value the stored
///    preferences disagree with, and the read then puts the stored one back.
///    Read first, the setters compare against what is stored, and every later
///    `load` - including the one `LinkService` awaits in each reconcile -
///    returns without reading.
///  * the two setters last.
///
/// `resetFirmwareState` rewinds its singletons by hand for the same reason,
/// and ADR 0002 is about the day this stops being necessary. A helper rather
/// than a `setUp` in `flutter_test_config.dart`: the `KnownDevicesStore`
/// comment there argues against adding singletons to it, and every caller
/// sets values after the rewind anyway.
Future<void> rewindDeviceSettings({
  required bool usbAuto,
  required bool bleAuto,
}) async {
  final settings = DeviceSettings.instance..reset();
  await settings.load();
  await settings.setAutoConnectUsb(usbAuto);
  await settings.setAutoConnectBle(bleAuto);
}

/// Lets [LinkService]'s reconcile debounce run out, and the reconcile behind
/// it - and fails if no reconcile ran while it waited.
///
/// [LinkService.usbDebounce] and a margin for the reconcile itself, which
/// awaits the settings, the USB enumeration and whatever the fake's dial
/// does. On time, that is under two debounces, as long as the debounce
/// exceeds the margin; late, it is the margin past the poll that sees the
/// pass start, at most [_latePoll] after it. Either way a reconcile that the
/// pass schedules again has not run yet when this
/// returns - 'gets its turn once the cable has refused' in
/// `link_autoconnect_test.dart` relies on exactly that.
///
/// The margin covers the broadcast hop before the service starts its own
/// debounce, then the reconcile's awaits, and the remembered Bluetooth dial,
/// which is two passes inside one margin - the first arms the wait, the wait
/// answers a turn later, and that answer runs the second pass, which dials.
/// 5 ms is the local floor; 50 ms flaked on CI. The link files wait this out
/// nearer three hundred times a run, so each 50 ms is about fifteen seconds
/// of test time. A pass that starts late is polled for, below; one that runs
/// long is not, so if a link test turns flaky on CI, raise the margin here,
/// not in the test - and keep it under [LinkService.usbDebounce] less
/// [_latePoll], or the rescheduled pass described above lands before this
/// returns.
///
/// A real delay, not a fake clock's. A `testWidgets` body builds the service
/// and calls this inside the same `WidgetTester.runAsync`, as
/// `auto_connect_hint_test.dart` does. Built outside it, the service's
/// debounce runs on the fake clock, which this delay never advances; called
/// outside it, this delay never completes.
///
/// **It checks that a pass ran**, by [LinkService.passes] on the service this
/// test built with [linkServiceFor]. A test asserting that something did not
/// happen - not dialled, not let go - passes just as well when no reconcile
/// ran at all: on a runner slower than the margin, or after a change that
/// stops a pass being scheduled on that path. #676. A pass that is only late
/// is polled for until it starts, every 20 ms for up to two seconds, and then
/// given the margin past the poll that sees it, as one on time is: that is a
/// slow runner, not a regression.
///
/// It counts a pass when the pass starts, not when it decides. That is enough
/// because nothing a pass awaits before it decides is real I/O or a timer:
/// once started, it runs to its decision - or to a dial a fake parks - in
/// microtasks, which all drain before this wait's own timer can fire. A real
/// delay or real I/O inside a pass would leave only the margin between its
/// start and its decision, and a negative test could then pass on a pass that
/// started and had not yet decided.
///
/// [forReconcile] false is for a wait that is not for a reconcile, such as a
/// cancel landing, a Bluetooth wait answered no, or a loop in which only some
/// rounds reconcile. Nothing is checked then.
Future<void> settle({bool forReconcile = true}) async {
  if (!forReconcile) {
    return Future<void>.delayed(LinkService.usbDebounce + _margin);
  }
  final service = _watched;
  if (service == null) {
    fail(
      'settle() checks a reconcile ran, and no service was built with '
      'linkServiceFor',
    );
  }
  final before = service.passes;
  await Future<void>.delayed(LinkService.usbDebounce + _margin);
  // Only when late: the margin again after an on-time pass would add it to
  // every checked wait.
  if (service.passes == before) {
    for (var i = 0; service.passes == before && i < _latePolls; i++) {
      await Future<void>.delayed(_latePoll);
    }
    if (service.passes != before) await Future<void>.delayed(_margin);
  }
  expect(
    service.passes,
    greaterThan(before),
    reason:
        'no reconcile ran while settle() waited, so whatever is asserted '
        'next was not decided by one. A wait for something else is '
        'settle(forReconcile: false).',
  );
}

const _margin = Duration(milliseconds: 150);
const _latePoll = Duration(milliseconds: 20);
const _latePolls = 100;

/// [LinkService.forTest] for [client], remembered as the service [settle]
/// checks until this test ends. Called twice in one test, as a relaunch is,
/// the later service is the one checked.
LinkService linkServiceFor(FlipperClient client) {
  addTearDown(() => _watched = null);
  return _watched = LinkService.forTest(client);
}

LinkService? _watched;
