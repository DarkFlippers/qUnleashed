// Holds the Android USB filter to the Flipper's own ids.
//
// `device_filter.xml` is the list Android checks when a USB device is plugged
// in, to decide whether to offer "Open qUnleashed?". It once also matched by
// device class - every CDC ACM device and every vendor-specific one - so the
// prompt came up for any USB-serial adapter or Arduino, none of which the app
// can use (#641). Nothing else reads the file before a merge: `flutter
// analyze` excludes `android/**`, and no Android build runs on a pull request.
//
// The ids are the ones flipperlib accepts: `UsbPlatform.flipperVid` and
// `flipperPid` in `transport/usb/platform.dart`, which the package does not
// export, and the DFU bootloader's, which it does.
import 'dart:io';

import 'package:flipperlib/flipperlib.dart'
    show stmDfuProductId, stmDfuVendorId;
import 'package:flutter_test/flutter_test.dart';

const _filterPath = 'android/app/src/main/res/xml/device_filter.xml';

/// The Flipper's serial port: `furi_hal_usb_cdc.c` in the firmware.
const _flipperVid = 0x0483;
const _flipperPid = 0x5740;

void main() {
  final entries = _usbDevices(File(_filterPath).readAsStringSync());

  test('every entry names a vendor and a product, not a device class', () {
    for (final entry in entries) {
      expect(entry, contains('vendor-id='), reason: entry);
      expect(entry, contains('product-id='), reason: entry);
      expect(entry, isNot(contains('class=')), reason: entry);
    }
  });

  test('the entries are the Flipper and its DFU bootloader', () {
    expect(entries.map(_ids).toSet(), {
      (_flipperVid, _flipperPid),
      (stmDfuVendorId, stmDfuProductId),
    });
  });
}

/// Every `<usb-device ...>` element, comments removed first so that one
/// commented out is not read as live.
List<String> _usbDevices(String xml) => RegExp(r'<usb-device\b[^>]*>')
    .allMatches(xml.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), ''))
    .map((m) => m[0]!)
    .toList();

(int, int) _ids(String entry) {
  int attribute(String name) =>
      int.parse(RegExp('$name="(\\d+)"').firstMatch(entry)![1]!);
  return (attribute('vendor-id'), attribute('product-id'));
}
