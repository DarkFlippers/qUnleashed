import 'package:flipperlib/flipperlib.dart' hide DateTime;

/// A [FlipperDevice] for a connection event to carry, and the discovery stub
/// it needs.
///
/// **Its own file, small on purpose.** It began with two files that wanted
/// one: `firmware_fixture`'s
/// `FakeFlipperClient.arriveWithDevice` (#413) and
/// `appbar_device_subtitle_test.dart`, where this started as `_Discovered`.
/// Putting it in `firmware_fixture.dart` would have made a test about an app
/// bar depend on the firmware directory feed and - since #413 - on
/// `archive_fakes.dart` behind it, with the archive controller, its storage
/// and a `path_provider` mock, for twelve lines. A second copy would drift
/// against a submodule signature instead. This is the third option.
///
/// [transport] is USB unless a caller says otherwise, which
/// `link_fixture.dart`'s `ble()` and `firmware_installer_test.dart`'s
/// `device()` do. Five files had carried a private copy with a transport in
/// it: the four whose `usb`/`ble` now live in `link_fixture.dart`, and
/// `firmware_installer_test.dart`. #468.
class FakeDiscovered implements DiscoveredDevice {
  const FakeDiscovered(this.id, {this.transport = DeviceTransport.usb});

  @override
  final String id;

  @override
  String get name => id;

  @override
  final DeviceTransport transport;
}

/// A USB Flipper, identified by [id] and named [name].
FlipperDevice flipperDevice(String id, String name) => FlipperDevice(
  id: id,
  name: name,
  link: FlipperLink.usb,
  source: FakeDiscovered(id),
);
