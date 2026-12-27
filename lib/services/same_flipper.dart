// The Flipper a piece of work began on, kept across a reconnect. ADR 0002.
import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'storage/paths.dart' show normalizeFlipperDeviceName;

/// Whether a binding that has died may be replaced by [nowAlive]/[nowId]: only
/// by a live one to the same Flipper, as [unitId] tells it.
///
/// A link that drops and is brought back by hand is a new session to the same
/// device, and a save that failed while it was down has to be able to go
/// through on it - otherwise "Not saved" with a Retry that can never work is
/// all the page has left. Another Flipper is never the same one, however the
/// user got to it.
@visibleForTesting
bool rebindsTo({
  required bool wasAlive,
  required String? wasId,
  required bool nowAlive,
  required String? nowId,
}) => !wasAlive && nowAlive && wasId != null && wasId == nowId;

/// What tells one Flipper from another across a reconnect, or null when the
/// link gives nothing that does.
///
/// Not [FlipperDevice.id] as such. Over Bluetooth it is the device's address
/// (a per-phone identifier on iOS), one per Flipper. Over USB it is the vendor
/// and product id on Android - `1155:22336` for every Flipper Zero - and a
/// port path on desktop, which on Linux the next Flipper plugged in is given
/// too. What the Flipper says over USB carries its own name instead
/// (`furi_hal_usb_cdc.c`): the serial number `flip_<name>`, which desktop
/// reports, and the product string `Flipper <name>`, which Android does and
/// flipperlib makes [FlipperDevice.name] - the serial number there takes a
/// permission the list is made without, and flipperlib does not pass it on
/// from Android at all. Neither, and a save that failed is not retried on
/// whatever is plugged in next.
@visibleForTesting
String? unitId({
  required FlipperLink link,
  required String id,
  required String name,
  String? serialNumber,
}) => switch (link) {
  FlipperLink.ble => 'ble:$id',
  FlipperLink.usb when serialNumber != null && serialNumber.isNotEmpty =>
    'usb:$serialNumber',
  FlipperLink.usb when name.startsWith('Flipper ') => 'usb:$name',
  FlipperLink.usb => null,
};

/// Whether [cable] is the Flipper that Bluetooth knows as [bleName].
///
/// Told by name, because before the cable is opened nothing else is on both
/// links: over USB it is in the serial number or the product string (see
/// [unitId]). False where the cable gives neither. Ignoring case, because
/// Windows does not promise to keep the case of a serial number.
bool isSameFlipperByName(FlipperDevice cable, String bleName) {
  final name = _nameOnCable(cable)?.toLowerCase();
  return name != null &&
      name == normalizeFlipperDeviceName(bleName)?.toLowerCase();
}

String? _nameOnCable(FlipperDevice cable) =>
    RegExp(
      '^flip_(.+)',
      caseSensitive: false,
    ).firstMatch(cable.serialNumber ?? '')?.group(1) ??
    (cable.name.startsWith('Flipper ')
        ? normalizeFlipperDeviceName(cable.name)
        : null);

String? _unitOf(FlipperDevice? device) => device == null
    ? null
    : unitId(
        link: device.link,
        id: device.id,
        name: device.name,
        serialNumber: device.serialNumber,
      );

/// The session current when this was built, or once that one has died a later
/// live session to the same Flipper (see [rebindsTo]) - never another one.
///
/// A request run under [binding] while the link is being brought back waits
/// for it in flipperlib; one run under a session that went for good fails
/// there, as a link error.
final class SameFlipper {
  SameFlipper(this._client) : _binding = _client.bindCurrentSession();

  final FlipperClient _client;
  FlipperSessionBinding _binding;

  FlipperSessionBinding get binding {
    if (!_binding.isAlive) {
      final fresh = _client.bindCurrentSession();
      if (rebindsTo(
        wasAlive: false,
        wasId: _unitOf(_binding.device),
        nowAlive: fresh.isAlive,
        nowId: _unitOf(fresh.device),
      )) {
        _binding = fresh;
      }
    }
    return _binding;
  }
}
