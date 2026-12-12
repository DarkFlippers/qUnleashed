// The `FlipperDevice`s a test hands a client or a service - `usb`, `ble` and
// `flipperDevice` - and the discovery stub under them.
//
// **Its own file, small on purpose.** It began with two files that wanted one:
// `firmware_fixture`'s `FakeFlipperClient.arriveWithDevice` (#413) and
// `appbar_device_subtitle_test.dart`, where the stub started as `_Discovered`.
// Putting it in `firmware_fixture.dart` would have made a test about an app
// bar depend on the firmware directory feed and - since #413 - on
// `archive_fakes.dart` behind it, with the archive controller, its storage
// and a `path_provider` mock, for twelve lines. A second copy would drift
// against a submodule signature instead. This is the third option.
//
// The same argument keeps the builders here rather than in
// `link_fixture.dart`, which re-exports `usb` and `ble` for the `LinkService`
// tests: a store test that wants a device should not pull the service in to
// get one. #468.
import 'package:flipperlib/flipperlib.dart' hide DateTime;

/// The discovery stub under every device here: named after its [id], and USB
/// unless a caller says otherwise - [ble] is the one that does.
class FakeDiscovered implements DiscoveredDevice {
  const FakeDiscovered(this.id, {this.transport = DeviceTransport.usb});

  @override
  final String id;

  @override
  String get name => id;

  @override
  final DeviceTransport transport;
}

/// A Flipper on a cable, named [name] or else its [id], optionally one that
/// reported a [serial].
///
/// [serial] defaults to null, which is a real shape: macOS and Linux report
/// no serial as null. `serial: ''` is the other real one - Windows'
/// `getParentSerialNumber` returns `''` from its own fallback - and both must
/// mean *no identity but the port*. #465.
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

/// A USB Flipper, identified by [id] and named [name]: [usb] with the name
/// required.
FlipperDevice flipperDevice(String id, String name) => usb(id, name: name);
