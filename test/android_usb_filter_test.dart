// Holds the Android USB filter to the ids flipperlib takes for a Flipper.
//
// `device_filter.xml` is the list Android checks when a USB device is plugged
// in, to decide whether to offer "Open qUnleashed?". It once also matched by
// USB class - CDC ACM with the AT-command protocol (2/2/1), and anything with
// a vendor-specific device or interface class (255). That covers the common
// USB-serial chips and many Arduinos, plus devices that are not serial at
// all, none of which the app can use (#641).
//
// Nothing else checks what the file matches: `flutter analyze` does not read
// Android resources, an Android build only checks that the file compiles, and
// the wrong prompt shows only on a phone with something else plugged in.
//
// The serial port's ids are copied, because flipperlib does not export
// `UsbPlatform.flipperVid` and `flipperPid` (`transport/usb/platform.dart`):
// a change there does not reach this test. The DFU ids are flipperlib's
// exported Dart constants, which the desktop path uses; Android decides DFU in
// Kotlin (`FlipperlibPlugin.isDfu`), with the same values.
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

  // A missing, empty or non-numeric id is no filter at all: Android skips an
  // id it cannot parse and then matches every vendor or product. Decimal, as
  // the file writes them.
  test(
    'every entry names a vendor and a product by number, not a USB class',
    () {
      for (final entry in entries) {
        expect(entry, matches(r'vendor-id="\d+"'), reason: entry);
        expect(entry, matches(r'product-id="\d+"'), reason: entry);
        expect(entry, isNot(contains('class=')), reason: entry);
      }
    },
  );

  test('the entries are the Flipper and its DFU bootloader', () {
    expect(entries.map(_ids).toSet(), {
      (_flipperVid, _flipperPid),
      (stmDfuVendorId, stmDfuProductId),
    });
  });
}

/// Every `<usb-device ...>` element, comments removed first so that one
/// commented out is not read as live.
List<String> _usbDevices(String xml) =>
    RegExp(r'<usb-device\b[^>]*>')
        .allMatches(xml.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), ''))
        .map((m) => m[0]!)
        .toList();

/// The entry's vendor and product ids, null where one is missing or not a
/// number, so that the set comparison names the entry rather than throwing.
(int?, int?) _ids(String entry) {
  int? attribute(String name) =>
      int.tryParse(RegExp('$name="([^"]*)"').firstMatch(entry)?[1] ?? '');
  return (attribute('vendor-id'), attribute('product-id'));
}
