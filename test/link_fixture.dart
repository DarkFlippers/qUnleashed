// What the `LinkService` tests share: the devices they hand the service, the
// feed half of a fake client, the rewind of the settings the service reads,
// and the wait for a reconcile.
//
// Shared rather than copied, for what #468 found the copies doing. Each fake
// that answered `connectBleAddress` wrote out flipperlib's signature, default
// timeout and all, and four files each kept a private `DiscoveredDevice`
// stub, so a change in the submodule was an edit per file. Three fakes
// carried one feed under three names, where an edit to one is invisible from
// the others and the names go on claiming they match. Five files rewound the
// settings by hand, in an order that matters, and two of them said why it
// takes a reset at all. And 400 ms in five files had no path back to the
// debounce it was derived from.
//
// A file keeps what it is about: its own dial - `connect`, `openCli`, what
// parks and what throws - and its own way of building the service, which
// closes over its own client.
import 'dart:async';

import 'package:flipperlib/flipperlib.dart' hide DateTime;
import 'package:qunleashed/services/connection/device_settings.dart';
import 'package:qunleashed/services/connection/link_service.dart';

import 'fake_device.dart';

/// A Flipper on a cable, named [name] or else its [id], optionally one that
/// reported a [serial].
///
/// [serial] defaults to null, which is the shape every case had before #465
/// and a real one: macOS and Linux report no serial as null. `serial: ''` is
/// the other real one - Windows' `getParentSerialNumber` returns `''` from its
/// own fallback - and both must mean *no identity but the port*.
FlipperDevice usb(String id, {String? name, String? serial}) => FlipperDevice(
  id: id,
  name: name ?? id,
  link: FlipperLink.usb,
  source: FakeDiscovered(id),
  serialNumber: serial,
);

/// A Flipper over Bluetooth, named [name] or else its [id].
///
/// [name], here and on [usb], is for the cases about the name rather than the
/// id: what the connection list shows and sorts by, and which entry survived
/// a write that folds ids together.
FlipperDevice ble(String id, {String? name}) => FlipperDevice(
  id: id,
  name: name ?? id,
  link: FlipperLink.ble,
  source: FakeDiscovered(id, transport: DeviceTransport.ble),
);

/// The half of a fake [FlipperClient] that no [LinkService] test is about: the
/// four streams the service subscribes to in `start`, what the platform
/// reports as present, the sessions held, the answers read off those, and a
/// switch to RPC and disconnects that do nothing.
///
/// A class that mixes this in declares its own dial - `connect`,
/// [dialBleAddress], `openCli` - and can still declare any member here; its
/// own wins. That is how `link_recovery_test.dart` counts the subscriptions on
/// [sessionsStream] and `link_entries_test.dart` turns some ports away in
/// [isFlipperDevice]. Whatever neither declares falls to [noSuchMethod], so a
/// member the service starts reading throws rather than answering something
/// made up.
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
/// and ADR 0002
/// is about the day this stops being necessary. A helper rather than a
/// `setUp` in `flutter_test_config.dart`: the `KnownDevicesStore` comment
/// there argues against adding singletons to it, and every caller sets values
/// after the rewind anyway.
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
/// it.
///
/// [LinkService.usbDebounce] and 150 ms for the reconcile itself, which
/// awaits the settings, the USB enumeration and whatever the fake's dial
/// does. Under two debounces, as long as the debounce exceeds that 150 ms, so
/// a reconcile that one schedules again has not run yet when this returns -
/// 'gets its turn once the cable has refused' in `link_autoconnect_test.dart`
/// relies on exactly that.
///
/// A real delay, not a fake clock's. A `testWidgets` body builds the service
/// and calls this inside the same `WidgetTester.runAsync`, as
/// `auto_connect_hint_test.dart` does. Built outside it, the service's
/// debounce runs on the fake clock, which this delay never advances; called
/// outside it, this delay never completes.
Future<void> settle() => Future<void>.delayed(
  LinkService.usbDebounce + const Duration(milliseconds: 150),
);
